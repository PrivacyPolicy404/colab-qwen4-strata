"""N chats simultáneos (2 turnos, prompts de ~1K y ~14K) contra el endpoint local.

Uso: bench_parallel.py ETIQUETA CARPETA_CON_MD [N]
El corpus debe tener varios cientos de KB de .md (p. ej. docs/ de un clon de Strata).
Usá una ETIQUETA nueva en cada corrida: forma parte del prompt y evita reusar la caché.
"""
import concurrent.futures as cf, glob, json, sys, threading, time, urllib.request

URL = "http://127.0.0.1:8080"
MODEL = "qwen4-35b-a3b-gsq-rco-iq3_s"
label, N = sys.argv[1], int(sys.argv[3]) if len(sys.argv) > 3 else 4
MAX_TOKENS = 400
docs = sorted(glob.glob(sys.argv[2] + "/*.md"))
corpus = "\n".join(open(f, errors="replace").read() for f in docs)


def chat(messages, barrier=None):
    body = json.dumps({"model": MODEL, "messages": messages, "stream": True, "max_tokens": MAX_TOKENS,
                       "reasoning_effort": "none", "temperature": 0.7, "top_p": 0.8, "top_k": 20,
                       "stream_options": {"include_usage": True}}).encode()
    req = urllib.request.Request(URL + "/v1/chat/completions", body,
                                 {"Content-Type": "application/json", "Authorization": "Bearer strata"})
    if barrier:
        barrier.wait()
    t0 = time.time(); first = last = None; text = ""; usage = {}
    with urllib.request.urlopen(req, timeout=900) as r:
        for raw in r:
            line = raw.decode(errors="replace").strip()
            if not line.startswith("data:") or line.endswith("[DONE]"):
                continue
            d = json.loads(line[5:])
            if d.get("error"):
                raise RuntimeError(d["error"])
            usage = d.get("usage") or usage
            for c in d.get("choices") or []:
                delta = c.get("delta") or {}
                piece = delta.get("content") or delta.get("reasoning_content") or ""
                if piece:
                    last = time.time(); first = first or last; text += piece
    out = usage.get("completion_tokens", 0)
    return {"t0": t0, "first": first, "last": last, "text": text, "out": out, "prompt": usage.get("prompt_tokens", 0),
            "ttft": first - t0, "tps": (out - 1) / max(last - first, 1e-6)}


def together(convs):
    b = threading.Barrier(len(convs))
    with cf.ThreadPoolExecutor(len(convs)) as ex:
        return list(ex.map(lambda m: chat(m, b), convs))


def report(name, rs):
    wall = max(r["last"] for r in rs) - min(r["t0"] for r in rs)
    print(f"[{label}] {name:<22} prompt={[r['prompt'] for r in rs]} ttft={[round(r['ttft'],1) for r in rs]} "
          f"tok/s por chat={[round(r['tps'],1) for r in rs]} total={sum(r['out'] for r in rs)/wall:.1f} tok/s pared={wall:.1f}s", flush=True)


chat([{"role": "user", "content": "Contá hasta cincuenta en palabras."}])  # warmup
chat([{"role": "user", "content": "Explicá qué es una tabla hash."}])
report("solo corto", [chat([{"role": "user", "content": "Explicá en detalle cómo funciona TCP."}])])
for size, chars in (("1K", 3500), ("14K", 47000)):
    convs = []
    for i in range(N):
        off = (i * 260_000 + (0 if size == "1K" else 90_000)) % max(1, len(corpus) - chars)
        convs.append([{"role": "user", "content": f"Documento {label}-{size}-{i}:\n{corpus[off:off+chars]}\n\nEscribí un análisis técnico extenso de este texto."}])
    rs = together(convs)
    report(f"{N} chats {size} turno 1", rs)
    for m, r in zip(convs, rs):
        m += [{"role": "assistant", "content": r["text"]}, {"role": "user", "content": "Ahora listá los riesgos y proponé pruebas concretas para cada uno."}]
    report(f"{N} chats {size} turno 2", together(convs))
