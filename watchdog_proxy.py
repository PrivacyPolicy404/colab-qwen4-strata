#!/usr/bin/env python3
"""Async HTTP/SSE reverse proxy with idle-timeout and hard-TTL watchdog for Google Colab.

Forwards requests from 127.0.0.1:<PROXY_PORT> to Strata at http://127.0.0.1:<STRATA_PORT>.
- Streams SSE / chunked responses in real time without buffering.
- Tracks inference activity only on POST to /v1/chat/completions, /v1/completions, /v1/messages.
- Ignores healthchecks (GET /, /health, /v1/models, /_watchdog/status) for idle tracking.
- Terminates Strata cleanly and calls google.colab.runtime.unassign() (or exits 0) on timeout.
"""

from __future__ import annotations

import argparse
import asyncio
import logging
import os
import signal
import sys
import time
from typing import Callable, Optional

from aiohttp import ClientSession, ClientTimeout, TCPConnector, web

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [watchdog] %(levelname)s %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
logger = logging.getLogger("watchdog_proxy")

# Hop-by-hop headers that must not be forwarded by a reverse proxy (RFC 7230 §6.1).
HOP_BY_HOP_HEADERS = frozenset(
    {
        "connection",
        "keep-alive",
        "proxy-authenticate",
        "proxy-authorization",
        "te",
        "trailers",
        "transfer-encoding",
        "upgrade",
    }
)

# Endpoints whose POST requests count as real inference activity.
INFERENCE_POST_PATHS = frozenset(
    {
        "/v1/chat/completions",
        "/v1/completions",
        "/v1/messages",
    }
)

# Healthcheck GET endpoints explicitly excluded from resetting last_activity.
HEALTHCHECK_GET_PATHS = frozenset(
    {
        "/",
        "/health",
        "/metrics",
        "/v1/models",
        "/_watchdog/status",
    }
)


def is_inference_request(method: str, path: str) -> bool:
    """Return True iff the request should reset idle activity tracking."""
    norm_method = method.upper()
    norm_path = path.rstrip("/") or "/"
    if norm_method == "GET" and norm_path in HEALTHCHECK_GET_PATHS:
        return False
    return norm_method == "POST" and norm_path in INFERENCE_POST_PATHS


def _filter_headers(headers: dict[str, str] | web.CIMultiDictProxy, *, drop_host: bool = False, drop_content_length: bool = False) -> dict[str, str]:
    """Filter hop-by-hop and optionally Host / Content-Length headers."""
    # Respect headers listed in the Connection header itself.
    extra_hop = set()
    conn_val = headers.get("Connection")
    if conn_val:
        for token in conn_val.split(","):
            tok = token.strip().lower()
            if tok:
                extra_hop.add(tok)

    filtered: dict[str, str] = {}
    for k, v in headers.items():
        lk = k.lower()
        if lk in HOP_BY_HOP_HEADERS or lk in extra_hop:
            continue
        if drop_host and lk == "host":
            continue
        if drop_content_length and lk == "content-length":
            continue
        filtered[k] = v
    return filtered


def _is_pid_alive(pid: int) -> bool:
    """Return True if process `pid` currently exists (and is not a reaped zombie)."""
    try:
        # If pid is a direct child that exited, reap it so os.kill(pid, 0) doesn't see a zombie.
        waited_pid, _ = os.waitpid(pid, os.WNOHANG)
        if waited_pid == pid:
            return False
    except ChildProcessError:
        pass
    except OSError:
        pass

    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


async def terminate_process(pid: Optional[int], grace_seconds: float = 5.0) -> None:
    """Terminate a process cleanly with SIGTERM, waiting up to grace_seconds before SIGKILL."""
    if not pid or pid <= 0:
        return
    if not _is_pid_alive(pid):
        logger.info("Proceso Strata (PID %d) ya no estaba activo.", pid)
        return

    logger.info("Enviando SIGTERM a Strata (PID %d)...", pid)
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    except OSError as exc:
        logger.warning("No se pudo enviar SIGTERM a PID %d: %s", pid, exc)
        return

    deadline = time.monotonic() + grace_seconds
    while time.monotonic() < deadline:
        if not _is_pid_alive(pid):
            logger.info("Strata (PID %d) terminó limpiamente tras SIGTERM.", pid)
            return
        await asyncio.sleep(0.2)

    if _is_pid_alive(pid):
        logger.warning("Strata (PID %d) no terminó en %.1fs; enviando SIGKILL.", pid, grace_seconds)
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        except OSError as exc:
            logger.warning("Error enviando SIGKILL a PID %d: %s", pid, exc)
        # Brief wait to reap if direct child
        await asyncio.sleep(0.1)
        _is_pid_alive(pid)


def colab_unassign() -> bool:
    """Attempt google.colab.runtime.unassign(). Returns True if invoked without error."""
    try:
        from google.colab import runtime  # type: ignore[import-not-found]

        logger.info("Invocando google.colab.runtime.unassign()...")
        runtime.unassign()
        logger.info("runtime.unassign() completado.")
        return True
    except ImportError:
        logger.info("google.colab no disponible (fuera del kernel de Colab); fallback a salida limpia.")
        return False
    except Exception as exc:
        logger.warning("runtime.unassign() falló (%s); fallback a salida limpia.", exc)
        return False


class WatchdogProxy:
    """Reverse proxy with real-time SSE streaming and idle/TTL shutdown watchdog."""

    def __init__(
        self,
        *,
        listen_host: str = "127.0.0.1",
        listen_port: int = 8080,
        upstream_url: str = "http://127.0.0.1:8081",
        strata_pid: Optional[int] = None,
        strata_stop_cmd: Optional[str] = None,
        idle_timeout_min: float = 20.0,
        hard_ttl_hours: float = 3.0,
        check_interval_sec: float = 30.0,
        unassign_on_shutdown: bool = True,
        on_shutdown_callback: Optional[Callable[[str], None]] = None,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self.listen_host = listen_host
        self.listen_port = listen_port
        self.upstream_url = upstream_url.rstrip("/")
        self.strata_pid = strata_pid
        self.strata_stop_cmd = strata_stop_cmd
        self.idle_timeout_sec = max(0.0, idle_timeout_min * 60.0)
        self.hard_ttl_sec = max(0.0, hard_ttl_hours * 3600.0)
        self.check_interval_sec = max(0.05, check_interval_sec)
        self.unassign_on_shutdown = unassign_on_shutdown
        self.on_shutdown_callback = on_shutdown_callback
        self._clock = clock

        now = self._clock()
        self.start_time: float = now
        self.last_activity: float = now
        self.active_requests: int = 0

        self.shutdown_event = asyncio.Event()
        self.shutdown_reason: Optional[str] = None
        self._shutdown_started = False

        self.app = web.Application(client_max_size=128 * 1024 * 1024)
        self.app.router.add_get("/_watchdog/status", self._handle_status)
        self.app.router.add_route("*", "/{tail:.*}", self._handle_proxy)

        self._client_session: Optional[ClientSession] = None
        self._runner: Optional[web.AppRunner] = None
        self._site: Optional[web.TCPSite] = None
        self._watchdog_task: Optional[asyncio.Task[None]] = None

    @property
    def bound_port(self) -> int:
        """Actual TCP port bound by the server (useful when listen_port=0 in tests)."""
        if self._site and self._site._server and self._site._server.sockets:  # type: ignore[attr-defined]
            return int(self._site._server.sockets[0].getsockname()[1])  # type: ignore[attr-defined]
        return self.listen_port

    async def _handle_status(self, request: web.Request) -> web.Response:
        """Diagnostic status endpoint (does NOT reset last_activity)."""
        now = self._clock()
        idle_sec = now - self.last_activity
        uptime_sec = now - self.start_time
        return web.json_response(
            {
                "status": "shutting_down" if self._shutdown_started else "ok",
                "active_requests": self.active_requests,
                "idle_seconds": round(idle_sec, 3),
                "idle_timeout_seconds": self.idle_timeout_sec,
                "uptime_seconds": round(uptime_sec, 3),
                "hard_ttl_seconds": self.hard_ttl_sec,
                "last_activity": self.last_activity,
                "upstream_url": self.upstream_url,
                "strata_pid": self.strata_pid,
                "shutdown_reason": self.shutdown_reason,
            }
        )

    async def _handle_proxy(self, request: web.Request) -> web.StreamResponse:
        assert self._client_session is not None

        track_activity = is_inference_request(request.method, request.path)
        if track_activity:
            self.active_requests += 1
            self.last_activity = self._clock()
            logger.info(
                "Inferencia iniciada: %s %s (active_requests=%d)",
                request.method,
                request.path,
                self.active_requests,
            )

        target_url = f"{self.upstream_url}{request.path_qs}"
        fwd_headers = _filter_headers(request.headers, drop_host=True)

        try:
            body = await request.read()
            async with self._client_session.request(
                method=request.method,
                url=target_url,
                headers=fwd_headers,
                data=body if body else None,
                allow_redirects=False,
            ) as upstream_resp:
                content_type = upstream_resp.headers.get("Content-Type", "")
                is_sse = "text/event-stream" in content_type.lower()
                is_chunked = "chunked" in upstream_resp.headers.get("Transfer-Encoding", "").lower()
                stream_mode = is_sse or is_chunked or ("Content-Length" not in upstream_resp.headers)

                resp_headers = _filter_headers(
                    upstream_resp.headers,
                    drop_content_length=stream_mode,
                )
                if is_sse:
                    resp_headers.setdefault("Cache-Control", "no-cache")
                    resp_headers["X-Accel-Buffering"] = "no"

                resp = web.StreamResponse(
                    status=upstream_resp.status,
                    reason=upstream_resp.reason,
                    headers=resp_headers,
                )
                if stream_mode:
                    resp.enable_chunked_encoding()

                await resp.prepare(request)

                # Forward every chunk immediately as it arrives from Strata (no buffering).
                async for chunk in upstream_resp.content.iter_any():
                    if not chunk:
                        continue
                    try:
                        await resp.write(chunk)
                    except (ConnectionResetError, asyncio.CancelledError):
                        logger.info("Cliente desconectado durante stream en %s", request.path)
                        break

                try:
                    await resp.write_eof()
                except (ConnectionResetError, RuntimeError):
                    pass

                return resp
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            logger.error("Error reenviando %s %s a %s: %s", request.method, request.path, target_url, exc)
            return web.json_response(
                {"error": {"message": f"Upstream proxy error: {exc}", "type": "proxy_error"}},
                status=502,
            )
        finally:
            if track_activity:
                self.active_requests = max(0, self.active_requests - 1)
                self.last_activity = self._clock()
                logger.info(
                    "Inferencia finalizada: %s %s (active_requests=%d)",
                    request.method,
                    request.path,
                    self.active_requests,
                )

    def check_shutdown_condition(self) -> Optional[str]:
        """Evaluate watchdog conditions and return reason string if shutdown should fire."""
        now = self._clock()
        uptime = now - self.start_time
        if self.hard_ttl_sec > 0 and uptime >= self.hard_ttl_sec:
            return f"hard_ttl ({uptime / 3600.0:.2f}h >= {self.hard_ttl_sec / 3600.0:.2f}h)"

        idle = now - self.last_activity
        if self.idle_timeout_sec > 0 and self.active_requests == 0 and idle >= self.idle_timeout_sec:
            return f"idle_timeout ({idle / 60.0:.2f}m >= {self.idle_timeout_sec / 60.0:.2f}m)"

        return None

    async def _watchdog_loop(self) -> None:
        logger.info(
            "Watchdog activo: idle_timeout=%.2f min, hard_ttl=%.2f h, check_interval=%.1f s",
            self.idle_timeout_sec / 60.0,
            self.hard_ttl_sec / 3600.0,
            self.check_interval_sec,
        )
        while not self.shutdown_event.is_set():
            try:
                await asyncio.wait_for(self.shutdown_event.wait(), timeout=self.check_interval_sec)
                break
            except asyncio.TimeoutError:
                pass

            reason = self.check_shutdown_condition()
            if reason:
                logger.warning("Condición de apagado alcanzada: %s", reason)
                await self.request_shutdown(reason)
                return

    async def request_shutdown(self, reason: str) -> None:
        if self._shutdown_started:
            return
        self._shutdown_started = True
        self.shutdown_reason = reason
        self.shutdown_event.set()
        if self.on_shutdown_callback:
            try:
                self.on_shutdown_callback(reason)
            except Exception as exc:
                logger.warning("Error en on_shutdown_callback: %s", exc)

    async def start(self) -> None:
        """Start the aiohttp client session, HTTP server, and background watchdog task."""
        timeout = ClientTimeout(total=None, sock_connect=30, sock_read=None)
        connector = TCPConnector(limit=100, force_close=False)
        self._client_session = ClientSession(
            timeout=timeout,
            connector=connector,
            auto_decompress=False,
        )
        self._runner = web.AppRunner(self.app, access_log=None)
        await self._runner.setup()
        self._site = web.TCPSite(self._runner, self.listen_host, self.listen_port)
        await self._site.start()
        logger.info(
            "Proxy escuchando en http://%s:%d -> %s (Strata PID: %s)",
            self.listen_host,
            self.bound_port,
            self.upstream_url,
            self.strata_pid or "no especificado",
        )
        self._watchdog_task = asyncio.create_task(self._watchdog_loop(), name="watchdog_loop")

    async def stop(self, *, execute_unassign: bool = True) -> None:
        """Stop proxy server, terminate Strata cleanly, and optionally unassign Colab runtime."""
        if not self._shutdown_started:
            self._shutdown_started = True
            self.shutdown_event.set()

        if self._watchdog_task and not self._watchdog_task.done():
            self._watchdog_task.cancel()
            try:
                await self._watchdog_task
            except asyncio.CancelledError:
                pass

        if self._runner:
            await self._runner.cleanup()
            self._runner = None
            self._site = None

        if self._client_session:
            await self._client_session.close()
            self._client_session = None

        if self.strata_stop_cmd:
            logger.info("Ejecutando comando de apagado de Strata: %s", self.strata_stop_cmd)
            try:
                proc = await asyncio.create_subprocess_shell(
                    self.strata_stop_cmd,
                    stdout=asyncio.subprocess.PIPE,
                    stderr=asyncio.subprocess.STDOUT,
                )
                try:
                    out, _ = await asyncio.wait_for(proc.communicate(), timeout=10.0)
                    if out:
                        logger.info("Salida stop Strata: %s", out.decode("utf-8", errors="replace").strip())
                except asyncio.TimeoutError:
                    logger.warning("Timeout ejecutando '%s'; terminando subproceso.", self.strata_stop_cmd)
                    proc.kill()
                    await proc.wait()
            except Exception as exc:
                logger.warning("Error ejecutando strata_stop_cmd: %s", exc)

        await terminate_process(self.strata_pid, grace_seconds=5.0)

        if execute_unassign and self.unassign_on_shutdown:
            colab_unassign()

    async def run_forever(self) -> int:
        """Start proxy, wait until shutdown is triggered, perform clean teardown, and return exit code."""
        loop = asyncio.get_running_loop()
        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                loop.add_signal_handler(
                    sig,
                    lambda s=sig: asyncio.create_task(self.request_shutdown(f"signal:{s.name}")),
                )
            except NotImplementedError:
                pass

        await self.start()
        try:
            await self.shutdown_event.wait()
        finally:
            logger.info("Iniciando secuencia de apagado (motivo: %s)...", self.shutdown_reason or "manual")
            await self.stop(execute_unassign=True)
        return 0


def parse_args(argv: Optional[list[str]] = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Reverse proxy HTTP/SSE con auto-shutdown para Strata en Google Colab."
    )
    parser.add_argument(
        "--listen-host",
        default=os.environ.get("PROXY_HOST", "127.0.0.1"),
        help="Host de escucha del proxy (default: 127.0.0.1)",
    )
    parser.add_argument(
        "--listen-port",
        type=int,
        default=int(os.environ.get("PROXY_PORT", "8080")),
        help="Puerto de escucha del proxy (default: $PROXY_PORT o 8080)",
    )
    parser.add_argument(
        "--upstream-url",
        default=os.environ.get(
            "STRATA_UPSTREAM_URL",
            f"http://127.0.0.1:{os.environ.get('STRATA_PORT', '8081')}",
        ),
        help="URL del servidor Strata (default: http://127.0.0.1:$STRATA_PORT)",
    )
    parser.add_argument(
        "--strata-pid",
        type=int,
        default=int(os.environ["STRATA_PID"]) if os.environ.get("STRATA_PID") else None,
        help="PID del proceso Strata para terminarlo limpiamente al apagar",
    )
    parser.add_argument(
        "--strata-stop-cmd",
        default=os.environ.get("STRATA_STOP_CMD") or None,
        help="Comando opcional para detener Strata limpiamente antes del SIGTERM (ej. 'strata launch --stop')",
    )
    parser.add_argument(
        "--idle-timeout-min",
        type=float,
        default=float(os.environ.get("IDLE_TIMEOUT_MIN", "20")),
        help="Minutos sin inferencia para apagar automáticamente (default: 20)",
    )
    parser.add_argument(
        "--hard-ttl-hours",
        type=float,
        default=float(os.environ.get("HARD_TTL_HOURS", "3")),
        help="Tope máximo en horas desde el arranque (default: 3)",
    )
    parser.add_argument(
        "--check-interval-sec",
        type=float,
        default=float(os.environ.get("WATCHDOG_CHECK_INTERVAL_SEC", "30")),
        help="Intervalo de chequeo del watchdog en segundos (default: 30)",
    )
    parser.add_argument(
        "--no-unassign",
        action="store_true",
        help="No llamar a google.colab.runtime.unassign() al apagar (útil para pruebas locales)",
    )
    return parser.parse_args(argv)


def main(argv: Optional[list[str]] = None) -> int:
    args = parse_args(argv)
    proxy = WatchdogProxy(
        listen_host=args.listen_host,
        listen_port=args.listen_port,
        upstream_url=args.upstream_url,
        strata_pid=args.strata_pid,
        strata_stop_cmd=args.strata_stop_cmd,
        idle_timeout_min=args.idle_timeout_min,
        hard_ttl_hours=args.hard_ttl_hours,
        check_interval_sec=args.check_interval_sec,
        unassign_on_shutdown=not args.no_unassign,
    )
    return asyncio.run(proxy.run_forever())


if __name__ == "__main__":
    sys.exit(main())
