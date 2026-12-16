---
name: colab-qwen4-strata
description: >-
  Runbook operativo para orquestadores (Neon, Opus, Codex, Pi) que delegan subtareas
  o subagentes en paralelo a Qwen4-35B-A3B corriendo en Google Colab L4 vía Strata
  (256K ctx, visión, MTP, caché de 4 conversaciones y auto-shutdown por inactividad).
  Usar antes de encender, consultar, paralelizar workers o apagar el servidor Colab L4.
---

# Qwen4-35B-A3B en Google Colab L4 (Strata) — Guía para Orquestadores

Esta máquina cuenta con un worker remoto de alto rendimiento corriendo **Qwen4-35B-A3B**
(`iq3s-abliterated`, SC117/ISTA GSQ-RCO Anchor-EF v2) en una **NVIDIA L4** (24 GB VRAM,
53 GB RAM) mediante **Strata**, expuesto localmente en `http://127.0.0.1:8080` vía túnel SSH.

> **Ruta de instalación:** `REPO_DIR="__REPO_DIR__"` *(si lo instalaste manualmente sin `setup.sh`, reemplazá por la ruta donde clonaste el repo).*

## 1. Cuándo usarlo (y cuándo NO)

* **Usarlo cuando:**
  * Hay un bloque real de trabajo delegable (múltiples ediciones, análisis de archivos grandes,
    generación/refactor de código, tests, debugging visual con capturas de pantalla de juegos/UI).
  * Podés despachar **2 a 4 subagentes en paralelo** para amortizar el costo por hora de la VM.
  * Necesitás contexto largo (**hasta 256K tokens**) o visión (`mmproj-BF16`) sin saturar la GPU local.
* **NO encender la L4 cuando:**
  * Es una única consulta trivial de 5 segundos (el arranque en frío demora ~5–6 min y gasta ~0.25 CU).
  * El trabajo implica código confidencial sujeto a políticas estrictas de residencia de datos (corre en cuenta personal de Google Colab).

## 2. Especificaciones y Rendimiento Esperado (Medido en L4)

| Parámetro | Valor real |
| --- | --- |
| **Endpoint OpenAI** | `http://127.0.0.1:8080/v1` (API key dummy: `strata`) |
| **Endpoint Anthropic** | `http://127.0.0.1:8080` (sin `/v1`) |
| **Model ID default** | `qwen4-35b-a3b-gsq-rco-iq3_s` |
| **Contexto** | `262,144` tokens (`256K`, KV `int8`) |
| **Visión** | **Activa** (`input_modalities: ["text", "image"]`, `mmproj-BF16`) |
| **Concurrencia** | **1 request activo a la vez** (`--parallel 1`) + **caché de 4 conversaciones**: hasta 4 workers en paralelo reusan 92–99% del prompt por turno |
| **Expertos en VRAM** | **100%** (`10,240 / 10,240`, `~18.6–19.4 / 22.3 GiB` útiles) |
| **Arranque en frío** | ~5–6 min (descarga ~1 min + verificación y preparación ~3 min + carga ~1 min; más si la descarga viene lenta) |
| **Prefill (warm)** | ~1,300–2,150 tok/s (11K tokens en ~5–6s) |
| **Decode (warm)** | ~50–80 tok/s en prompts cortos; 82–136 tok/s con 4 workers reales de 29K–48K tokens (60–92% aceptación MTP) |
| **Costo real** | **~2.73 CU/hora de reloj** (Colab cobra tiempo de VM, NO tokens) |

> **Nota sobre warmup:** el primer request tras el arranque en frío suele ser más lento (~30–40 tok/s) mientras se calientan las páginas de la tabla PLE (`20.3 GiB` en RAM) y los clocks de la L4. A partir del 2.º turno alcanza velocidad plena.

## 3. Procedimiento Operativo

### Paso 1 — Verificar si ya está encendido (0 costo, NO resetea el idle timer)
```bash
curl -fsS --max-time 2 http://127.0.0.1:8080/v1/models
curl -fsS --max-time 2 http://127.0.0.1:8080/_watchdog/status
```
* Si responde `200 OK` con `qwen4-35b-a3b-gsq-rco-iq3_s`, ya está listo para usar al instante.
* Los `GET` a `/v1/models`, `/_watchdog/status`, `/metrics` y `/health` **no** resetean el watchdog.

### Paso 2 — Encender la L4 si no está activa
* **Para orquestadores / modo headless (background):**
  ```bash
  python3 -c 'import os, sys; os.getpgrp() == os.getpid() and os.fork() and os._exit(0); os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
    __REPO_DIR__/launch_local.sh > /tmp/colab-qwen4-strata.log 2>&1 < /dev/null &
  ```
  Esperar hasta que `http://127.0.0.1:8080/v1/models` responda (típico: ~5–6 min en frío). Monitorear avance en `/tmp/colab-qwen4-strata.log`.
  * *Troubleshooting `HTTP 503` al asignar L4:* el frontend de Google corta la asignación a los ~30 s. `launch_local.sh` ya reintenta con backoff (`COLAB_CLI_ASSIGN_RETRIES=3`, 10/20/40 s); **no** agregues loops propios, pueden gatillar rate-limit de la cuenta. Si igual falla, pedile al usuario que conecte una **GPU L4** desde `https://colab.research.google.com` (*Entorno de ejecución → Cambiar tipo*) y volvé a correr `launch_local.sh`: adopta ese runtime como `qwen4-strata-l4`. Esto también sirve para aceptar los términos si es la primera vez que la cuenta usa GPU paga.
  * **Ojo con la adopción:** el launcher adopta cualquier runtime del tipo de GPU pedido que esté activo en la cuenta y no esté registrado en el CLI, y `colab stop` o el watchdog lo apagan al terminar. Si el usuario tiene otro notebook corriendo en una L4, avisale antes de lanzar.
* **Para sesión interactiva humana con Pi:** correr `cpi` (o `cpi -c`).

### Paso 3 — Invocar workers (OpenAI API o Pi headless)
* **Vía Pi headless (ideal para delegar tareas con herramientas de lectura/edición/bash):**
  ```bash
  pi -p --no-session --model colab-strata/qwen4-35b-a3b-gsq-rco-iq3_s --thinking high "Tu tarea concreta"
  ```
  Para pasar capturas en Pi (debugging visual de videojuegos/UI):
  ```bash
  pi -p --no-session --model colab-strata/qwen4-35b-a3b-gsq-rco-iq3_s --thinking high @captura.png "Describí los artefactos visuales y sugerí la causa"
  ```
* **Vía HTTP directo (OpenAI-compatible):** `POST http://127.0.0.1:8080/v1/chat/completions` con `"model": "qwen4-35b-a3b-gsq-rco-iq3_s"`, `"stream": true`, `"reasoning_effort": "low"|"high"|"xhigh"`, y opcionalmente `"image_url"` en base64.
* **Sampling recomendado:**
  * Coding / agentes (thinking): `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`, `presence_penalty=0.0`, `repetition_penalty=1.0`.
  * Consultas rápidas (`reasoning_effort: "none"`): `temperature=0.7`, `top_p=0.80`, `top_k=20`, `presence_penalty=1.5`.

### Paso 4 — Apagar al terminar el bloque de trabajo (ahorra CU)
Aunque existe un **watchdog automático** (`IDLE_TIMEOUT_MIN=20`, `HARD_TTL_HOURS=3`), si sabés que terminaste la tanda de trabajo, apagá la VM de inmediato para no regalar 20 min de CU (~0.9 CU):
```bash
__REPO_DIR__/.venv/bin/colab stop -s qwen4-strata-l4
__REPO_DIR__/.venv/bin/colab sessions
```
Consultar saldo de Compute Units:
```bash
__REPO_DIR__/.venv/bin/colab usage
```

### Reiniciar Strata sin perder la VM (para cambiar flags)
Conserva el disco de la VM y evita volver a bajar ~39 GB (recarga en ~2–3 min):
1. En la terminal donde corre `launch_local.sh`: `Ctrl+C` y responder **`n`** a "¿Apagar la VM?".
2. `__REPO_DIR__/.venv/bin/colab restart-kernel -s qwen4-strata-l4`
3. Editar `__REPO_DIR__/config.env` y volver a correr `__REPO_DIR__/launch_local.sh`.

> **Solo funciona si el launcher corre en una terminal interactiva.** Lanzado en background (`setsid ... < /dev/null`), al recibir `SIGINT`/`SIGTERM` apaga la VM sin preguntar.

## 4. Reglas de Eficiencia para Orquestadores

1. **Agrupá 2–4 workers en la misma tanda:** Colab cobra por **tiempo de reloj**, no por tokens, así que agrupar amortiza el arranque y el idle. Strata atiende un turno a la vez (los demás esperan en cola) y mantiene 4 conversaciones en caché; con más de 4 workers se pierde ese reuso. `STRATA_PARALLEL=4` (con `STRATA_BATCH_MTP=0`) solo conviene para varios agentes de muchos turnos cortos: con contexto en caché rinde ~108 tok/s en total contra ~70, pero tarda el doble en leer 4 prompts largos nuevos a la vez.
2. **Calibrá `reasoning_effort` según la dificultad:**
   * `low`: tareas mecánicas (buscar patrones, resumir logs, describir una captura simple, formatear).
   * `high` *(default)*: coding, refactors, tests, análisis de bugs normales.
   * `xhigh`: **solo on-demand** para bugs complejos (shaders, física, concurrencia) o cuando `high` falló. Genera 2–4× más tokens de pensamiento.
3. **Aprovechá el caché de conversación:** mantené prompts de sistema y prefijos de contexto estables para reutilizar KV cache (`11.5 GiB` RAM + `32 GiB` SSD en Strata) y evitar re-prefillear decenas de miles de tokens en cada turno.
4. **Imágenes para debugging visual:** preferí capturas ≤ 1080p (PNG/JPEG) para mantener bajo el consumo temporal de VRAM del ViT.
5. **Telemetría opcional (`llama-panel`):** si existe `~/.cache/llama-panel`, `launch_local.sh` sincroniza automáticamente `/metrics` hacia `metrics.sqlite`.

## 5. Configuración
* Archivo local (gitignored): `__REPO_DIR__/config.env` (plantilla en `config.env.example`).
* Variables útiles: `MODEL_PACK` (`iq3s-abliterated` default, `iq3s`, `iq3xxs`, `iq3xxs-abliterated`, `balanced`, `balanced-v3`, `compact-v3`), `COLAB_GPU` (`L4` default, `A100`, `G4`), `IDLE_TIMEOUT_MIN` (`20`), `HARD_TTL_HOURS` (`3`), `STRATA_PARALLEL` (`1`), `STRATA_BATCH_MTP` (`0`), `COLAB_ASSIGN_PROXY` (`auto`), `STRATA_EFFORT` (`high`), `STRATA_VISION` (`on`).
