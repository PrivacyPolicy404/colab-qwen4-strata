#!/usr/bin/env python3
"""Local tests for watchdog_proxy.py using a mocked upstream Strata server on 127.0.0.1."""

from __future__ import annotations

import asyncio
import json
import subprocess
import sys
import time
import unittest
from aiohttp import ClientSession, web

import watchdog_proxy


class MockStrataServer:
    """Mock OpenAI/Anthropic upstream server supporting /v1/models and streaming SSE."""

    def __init__(self, chunk_delay: float = 0.08, num_chunks: int = 4) -> None:
        self.chunk_delay = chunk_delay
        self.num_chunks = num_chunks
        self.app = web.Application()
        self.app.router.add_get("/v1/models", self._models)
        self.app.router.add_get("/health", self._health)
        self.app.router.add_get("/metrics", self._metrics)
        self.app.router.add_get("/", self._root)
        self.app.router.add_post("/v1/chat/completions", self._chat_completions)
        self.app.router.add_post("/v1/completions", self._completions)
        self.app.router.add_post("/v1/messages", self._messages)
        self._runner: web.AppRunner | None = None
        self._site: web.TCPSite | None = None
        self.port: int = 0

    async def _models(self, request: web.Request) -> web.Response:
        return web.json_response({"object": "list", "data": [{"id": "qwen4-35b-a3b"}]})

    async def _health(self, request: web.Request) -> web.Response:
        return web.json_response({"status": "ok"})

    async def _metrics(self, request: web.Request) -> web.Response:
        return web.json_response({"engine": {"max_context": 65536}, "requests": []})

    async def _root(self, request: web.Request) -> web.Response:
        return web.Response(text="Strata Mock OK")

    async def _chat_completions(self, request: web.Request) -> web.StreamResponse:
        payload = await request.json()
        if payload.get("stream"):
            resp = web.StreamResponse(
                status=200,
                headers={"Content-Type": "text/event-stream", "Cache-Control": "no-cache"},
            )
            await resp.prepare(request)
            for idx in range(self.num_chunks):
                chunk = {
                    "id": "chatcmpl-test",
                    "object": "chat.completion.chunk",
                    "choices": [{"index": 0, "delta": {"content": f"tok{idx} "}}],
                }
                await resp.write(f"data: {json.dumps(chunk)}\n\n".encode("utf-8"))
                await asyncio.sleep(self.chunk_delay)
            await resp.write(b"data: [DONE]\n\n")
            await resp.write_eof()
            return resp
        return web.json_response(
            {
                "id": "chatcmpl-test",
                "choices": [{"index": 0, "message": {"role": "assistant", "content": "ok"}}],
            }
        )

    async def _completions(self, request: web.Request) -> web.Response:
        return web.json_response({"id": "cmpl-test", "choices": [{"text": "ok"}]})

    async def _messages(self, request: web.Request) -> web.Response:
        return web.json_response({"id": "msg-test", "content": [{"type": "text", "text": "ok"}]})

    async def start(self) -> int:
        self._runner = web.AppRunner(self.app, access_log=None)
        await self._runner.setup()
        self._site = web.TCPSite(self._runner, "127.0.0.1", 0)
        await self._site.start()
        assert self._site._server and self._site._server.sockets  # type: ignore[attr-defined]
        self.port = int(self._site._server.sockets[0].getsockname()[1])  # type: ignore[attr-defined]
        return self.port

    async def stop(self) -> None:
        if self._runner:
            await self._runner.cleanup()
            self._runner = None
            self._site = None


class WatchdogProxyTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self) -> None:
        self.upstream = MockStrataServer(chunk_delay=0.08, num_chunks=4)
        self.upstream_port = await self.upstream.start()

    async def asyncTearDown(self) -> None:
        await self.upstream.stop()

    async def test_healthchecks_do_not_reset_last_activity(self) -> None:
        proxy = watchdog_proxy.WatchdogProxy(
            listen_host="127.0.0.1",
            listen_port=0,
            upstream_url=f"http://127.0.0.1:{self.upstream_port}",
            idle_timeout_min=10.0,
            hard_ttl_hours=3.0,
            check_interval_sec=0.5,
            unassign_on_shutdown=False,
        )
        await proxy.start()
        try:
            initial_activity = proxy.last_activity
            await asyncio.sleep(0.05)

            async with ClientSession() as client:
                for path in ("/v1/models", "/health", "/metrics", "/", "/_watchdog/status"):
                    async with client.get(f"http://127.0.0.1:{proxy.bound_port}{path}") as resp:
                        self.assertEqual(resp.status, 200)
                        await resp.read()

            self.assertEqual(
                proxy.last_activity,
                initial_activity,
                "GET healthchecks (/v1/models, /health, /, /_watchdog/status) no deben resetear last_activity",
            )
            self.assertEqual(proxy.active_requests, 0)
        finally:
            await proxy.stop(execute_unassign=False)

    async def test_streaming_chat_completions_resets_activity_without_buffering(self) -> None:
        proxy = watchdog_proxy.WatchdogProxy(
            listen_host="127.0.0.1",
            listen_port=0,
            upstream_url=f"http://127.0.0.1:{self.upstream_port}",
            idle_timeout_min=10.0,
            hard_ttl_hours=3.0,
            check_interval_sec=0.5,
            unassign_on_shutdown=False,
        )
        await proxy.start()
        try:
            initial_activity = proxy.last_activity
            await asyncio.sleep(0.05)

            arrival_times: list[float] = []
            chunks_text: list[str] = []
            saw_active_during_stream = False

            async with ClientSession() as client:
                async with client.post(
                    f"http://127.0.0.1:{proxy.bound_port}/v1/chat/completions",
                    json={"model": "qwen4-35b-a3b", "stream": True, "messages": [{"role": "user", "content": "hi"}]},
                ) as resp:
                    self.assertEqual(resp.status, 200)
                    self.assertIn("text/event-stream", resp.headers.get("Content-Type", ""))
                    async for raw_chunk in resp.content.iter_any():
                        if raw_chunk:
                            arrival_times.append(time.monotonic())
                            chunks_text.append(raw_chunk.decode("utf-8"))
                            if proxy.active_requests == 1:
                                saw_active_during_stream = True

            full_body = "".join(chunks_text)
            self.assertIn("tok0", full_body)
            self.assertIn("tok3", full_body)
            self.assertIn("[DONE]", full_body)
            self.assertTrue(saw_active_during_stream, "active_requests debe ser 1 durante el streaming")
            self.assertEqual(proxy.active_requests, 0, "active_requests debe volver a 0 al finalizar")
            self.assertGreater(
                proxy.last_activity,
                initial_activity,
                "POST /v1/chat/completions debe resetear last_activity",
            )

            # Verify unbuffered streaming: multiple chunks arrived progressively over time
            # rather than all at once at the end.
            self.assertGreaterEqual(len(arrival_times), 3, f"Esperábamos múltiples chunks progresivos, recibidos: {len(arrival_times)}")
            span = arrival_times[-1] - arrival_times[0]
            self.assertGreater(
                span,
                self.upstream.chunk_delay * 1.5,
                f"Los chunks deben llegar progresivamente sin buffering (span={span:.3f}s)",
            )
        finally:
            await proxy.stop(execute_unassign=False)

    async def test_idle_timeout_waits_for_active_requests_then_terminates_strata(self) -> None:
        # Spawn a dummy child process representing Strata
        dummy_strata = subprocess.Popen([sys.executable, "-c", "import time; time.sleep(60)"])
        try:
            shutdown_reasons: list[str] = []
            # Very short idle timeout (0.3s = 0.005 min) and fast watchdog interval (0.05s)
            proxy = watchdog_proxy.WatchdogProxy(
                listen_host="127.0.0.1",
                listen_port=0,
                upstream_url=f"http://127.0.0.1:{self.upstream_port}",
                strata_pid=dummy_strata.pid,
                idle_timeout_min=0.35 / 60.0,
                hard_ttl_hours=3.0,
                check_interval_sec=0.05,
                unassign_on_shutdown=False,
                on_shutdown_callback=shutdown_reasons.append,
            )

            await proxy.start()

            # Start an active stream that lasts ~0.32s while periodically pinging /v1/models
            async with ClientSession() as client:
                async with client.post(
                    f"http://127.0.0.1:{proxy.bound_port}/v1/chat/completions",
                    json={"model": "qwen4-35b-a3b", "stream": True, "messages": []},
                ) as resp:
                    await resp.read()
                    # Must not have shut down while the active request was running
                    self.assertFalse(proxy.shutdown_event.is_set())

                # Now send GET /v1/models while idle; it MUST NOT prevent idle_timeout from firing
                await asyncio.sleep(0.15)
                async with client.get(f"http://127.0.0.1:{proxy.bound_port}/v1/models") as resp:
                    self.assertEqual(resp.status, 200)
                    await resp.read()

            # Wait for idle timeout to trigger automatically
            await asyncio.wait_for(proxy.shutdown_event.wait(), timeout=2.0)
            self.assertEqual(len(shutdown_reasons), 1)
            self.assertIn("idle_timeout", shutdown_reasons[0])

            # Stop proxy and verify dummy Strata process was cleanly terminated
            await proxy.stop(execute_unassign=False)
            self.assertIsNotNone(dummy_strata.poll(), "El proceso Strata debe haber sido terminado")
        finally:
            if dummy_strata.poll() is None:
                dummy_strata.kill()
                dummy_strata.wait()

    async def test_hard_ttl_triggers_shutdown(self) -> None:
        proxy = watchdog_proxy.WatchdogProxy(
            listen_host="127.0.0.1",
            listen_port=0,
            upstream_url=f"http://127.0.0.1:{self.upstream_port}",
            idle_timeout_min=60.0,
            hard_ttl_hours=0.2 / 3600.0,  # 0.2s hard TTL
            check_interval_sec=0.05,
            unassign_on_shutdown=False,
        )
        await proxy.start()
        try:
            await asyncio.wait_for(proxy.shutdown_event.wait(), timeout=2.0)
            self.assertIsNotNone(proxy.shutdown_reason)
            self.assertIn("hard_ttl", proxy.shutdown_reason or "")
        finally:
            await proxy.stop(execute_unassign=False)

    def test_strata_metrics_sync_parser(self) -> None:
        import strata_metrics_sync

        sample = {
            "engine": {"model": "Qwen4-35B-A3B-Balanced.strata", "max_context": 65536, "drafting": "mtp", "tier": "B"},
            "requests": [
                {
                    "id": "532aab422609",
                    "time": 1797341991.58,
                    "duration_s": 3.3,
                    "prompt_tokens": 42,
                    "output_tokens": 200,
                    "prompt_ms": 139.5,
                    "decode_tok_s": 63.0,
                    "drafts_offered": 164,
                    "drafts_accepted": 105,
                },
                {
                    "id": "probe1",
                    "time": 1797341935.2,
                    "duration_s": 0.1,
                    "prompt_tokens": 23,
                    "output_tokens": 1,
                    "prompt_ms": 118.3,
                    "decode_tok_s": None,
                },
            ],
        }
        model_row, rows = strata_metrics_sync.parse_strata_metrics(sample)
        self.assertIsNotNone(model_row)
        self.assertEqual(len(rows), 1)
        r = rows[0]
        self.assertEqual(r["model"], "qwen4-35b-a3b-strata-l4")
        self.assertEqual(r["g_tps"], 63.0)
        self.assertAlmostEqual(r["p_tps"], 301.08, places=2)
        self.assertAlmostEqual(r["draft_rate"], 64.02, places=2)
        self.assertEqual(r["ctx_used"], 242)


if __name__ == "__main__":
    unittest.main()
