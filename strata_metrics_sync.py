#!/usr/bin/env python3
"""Sincroniza métricas de inferencia de Strata (/metrics) hacia ~/.cache/llama-panel/metrics.sqlite.

Permite ver en las gráficas de rendimiento de llama-panel las velocidades reales (p_tps, g_tps,
tasa de aceptación de MTP) de Qwen4-35B-A3B corriendo en Google Colab L4, lado a lado con los
modelos locales de llama-router.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import signal
import sqlite3
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

DEFAULT_DB = Path.home() / ".cache" / "llama-panel" / "metrics.sqlite"

SCHEMA = """
create table if not exists requests (
  port text, task integer, t_end real, t_start real, model text, args_hash text, ctx_size integer,
  p_tok integer, p_tps real, g_tok integer, g_tps real, draft_rate real, draft_acc integer, draft_gen integer,
  ctx_used integer,
  primary key (port, task, t_end));
create index if not exists requests_t on requests(t_end);
create table if not exists gpu (t real primary key, vram_mb real, gtt_mb real, busy real, sclk real);
create table if not exists models (args_hash text primary key, model text, args text, first_seen real);
create table if not exists meta (k text primary key, v text);
"""


def _stable_task_id(req_id: str) -> int:
    """Convierte el ID hex de request de Strata en un entero estable para la clave primaria."""
    digest = hashlib.sha1(req_id.encode("utf-8")).digest()
    return int.from_bytes(digest[:7], "big")


def parse_strata_metrics(
    payload: dict[str, Any],
    *,
    port_label: str = "colab-l4",
    model_name: str | None = None,
) -> tuple[dict[str, Any] | None, list[dict[str, Any]]]:
    """Convierte GET /metrics de Strata a registros compatibles con llama-panel/metrics.sqlite."""
    engine = payload.get("engine") or {}
    raw_model = model_name or "qwen4-35b-a3b-strata-l4"
    ctx_size = engine.get("max_context")
    spec = engine.get("drafting") or engine.get("spec") or "mtp"
    tier = engine.get("tier") or ""
    args_list = [
        "strata",
        f"--model={engine.get('model', raw_model)}",
        f"--ctx={ctx_size}",
        f"--drafting={spec}",
        f"--tier={tier}",
        "--gpu=colab-l4",
    ]
    ahash = hashlib.sha1(" ".join(args_list).encode("utf-8")).hexdigest()[:10]
    model_row = {
        "args_hash": ahash,
        "model": raw_model,
        "args": json.dumps(args_list),
        "first_seen": time.time(),
    }

    rows: list[dict[str, Any]] = []
    for req in payload.get("requests") or []:
        req_id = str(req.get("id") or "")
        if not req_id:
            continue
        g_tok = req.get("output_tokens")
        g_tps = req.get("decode_tok_s")
        # Ignorar el probe interno de 1 token sin velocidad de arranque
        if g_tps is None or not g_tok or int(g_tok) <= 1:
            continue

        t_end = float(req.get("time") or time.time())
        duration_s = float(req.get("duration_s") or 0.0)
        t_start = max(0.0, t_end - duration_s)

        p_tok = req.get("prompt_tokens")
        prompt_ms = req.get("prompt_ms")
        p_tps = None
        if p_tok and prompt_ms and float(prompt_ms) > 0:
            p_tps = round(float(p_tok) / (float(prompt_ms) / 1000.0), 2)

        draft_gen = req.get("drafts_offered")
        draft_acc = req.get("drafts_accepted")
        draft_rate = None
        if draft_gen and int(draft_gen) > 0 and draft_acc is not None:
            draft_rate = round(100.0 * float(draft_acc) / float(draft_gen), 2)

        ctx_used = (int(p_tok or 0) + int(g_tok or 0)) or None

        rows.append(
            {
                "port": port_label,
                "task": _stable_task_id(req_id),
                "t_end": t_end,
                "t_start": t_start,
                "model": raw_model,
                "args_hash": ahash,
                "ctx_size": int(ctx_size) if ctx_size else None,
                "p_tok": int(p_tok) if p_tok is not None else None,
                "p_tps": p_tps,
                "g_tok": int(g_tok),
                "g_tps": round(float(g_tps), 2),
                "draft_rate": draft_rate,
                "draft_acc": int(draft_acc) if draft_acc is not None else None,
                "draft_gen": int(draft_gen) if draft_gen is not None else None,
                "ctx_used": ctx_used,
            }
        )
    return model_row, rows


def sync_once(
    metrics_url: str,
    db_path: Path,
    *,
    port_label: str = "colab-l4",
    model_name: str | None = None,
    seen_ids: set[str] | None = None,
) -> int:
    """Lee /metrics una vez e inserta requests nuevos en metrics.sqlite. Devuelve cantidad insertada."""
    with urllib.request.urlopen(metrics_url, timeout=4) as resp:
        payload = json.loads(resp.read().decode("utf-8"))

    model_row, rows = parse_strata_metrics(payload, port_label=port_label, model_name=model_name)
    if not rows:
        return 0

    new_rows = []
    for r in rows:
        key = f"{r['port']}:{r['task']}:{r['t_end']}"
        if seen_ids is not None and key in seen_ids:
            continue
        new_rows.append(r)

    if not new_rows:
        return 0

    db_path.parent.mkdir(parents=True, exist_ok=True)
    conn = sqlite3.connect(db_path, timeout=10)
    try:
        conn.executescript(SCHEMA)
        if model_row:
            conn.execute(
                "insert or ignore into models values (?,?,?,?)",
                (model_row["args_hash"], model_row["model"], model_row["args"], model_row["first_seen"]),
            )
        cols = (
            "port", "task", "t_end", "t_start", "model", "args_hash", "ctx_size",
            "p_tok", "p_tps", "g_tok", "g_tps", "draft_rate", "draft_acc", "draft_gen", "ctx_used",
        )
        conn.executemany(
            f"insert or replace into requests ({','.join(cols)}) values ({','.join('?' * len(cols))})",
            [tuple(r[c] for c in cols) for r in new_rows],
        )
        conn.commit()
    finally:
        conn.close()

    if seen_ids is not None:
        for r in new_rows:
            seen_ids.add(f"{r['port']}:{r['task']}:{r['t_end']}")
    return len(new_rows)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Sincroniza /metrics de Strata hacia llama-panel metrics.sqlite")
    parser.add_argument("--url", default="http://127.0.0.1:8080/metrics")
    parser.add_argument("--db", default=str(DEFAULT_DB))
    parser.add_argument("--port-label", default="colab-l4")
    parser.add_argument("--model-name", default="qwen4-35b-a3b-strata-l4")
    parser.add_argument("--interval", type=float, default=5.0)
    parser.add_argument("--once", action="store_true")
    args = parser.parse_args(argv)

    db_path = Path(os.path.expanduser(args.db))
    seen: set[str] = set()

    if args.once:
        try:
            count = sync_once(args.url, db_path, port_label=args.port_label, model_name=args.model_name, seen_ids=seen)
            print(f"[metrics-sync] Sincronizados {count} requests en {db_path}", flush=True)
            return 0
        except Exception as exc:
            print(f"[metrics-sync] Error: {exc}", file=sys.stderr, flush=True)
            return 1

    stop = False

    def _stop(_sig: int, _frame: Any) -> None:
        nonlocal stop
        stop = True

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)

    while not stop:
        try:
            sync_once(args.url, db_path, port_label=args.port_label, model_name=args.model_name, seen_ids=seen)
        except (urllib.error.URLError, TimeoutError, OSError, ValueError):
            pass
        time.sleep(args.interval)
    return 0


if __name__ == "__main__":
    sys.exit(main())
