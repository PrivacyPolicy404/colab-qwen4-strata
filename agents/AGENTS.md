# Recursos de Inferencia Locales y Remotos (Guía Global para Orquestadores)

Esta máquina dispone de un worker remoto **Qwen4-35B-A3B** en **Google Colab L4** (Strata, 256K ctx, visión, 4 slots paralelos con MTP) expuesto en `http://127.0.0.1:8080/v1` (model ID `qwen4-35b-a3b-gsq-rco-iq3_s`, provider Pi `colab-strata`).

## Reglas rápidas de uso eficiente
* **Activá la skill `colab-qwen4-strata`** (`~/.agents/skills/colab-qwen4-strata/SKILL.md`) antes de encender, delegar o apagar el servidor de Colab.
* **Solo encender para bloques reales de trabajo:** el arranque en frío toma ~4–5 min y consume **~1.88 CU/hora de reloj** (no encender para 1 consulta trivial).
* **Paralelizar hasta 4 workers a la vez:** el servidor corre con `--parallel 4` y `STRATA_BATCH_MTP=1`. Agrupar 2–4 subtareas simultáneas ahorra ~3–4× Compute Units.
* **Elegir esfuerzo (`reasoning_effort`):** `low` para tareas mecánicas/logs/capturas simples, `high` (default) para coding y debugging, `xhigh` solo on-demand en bugs difíciles.
* **Visión disponible:** acepta imágenes (`mmproj-BF16`, preferiblemente ≤ 1080p) para debugging visual automatizado de juegos/UI.
* **Apagar al cerrar el bloque:** aunque el watchdog apaga la VM tras 20 min idle (o 3 h TTL), ejecutar `__REPO_DIR__/.venv/bin/colab stop -s qwen4-strata-l4` al terminar ahorra CU.
