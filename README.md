# colab-qwen4-strata

Levanta **Qwen4-35B-A3B** (256K de contexto, **visión**, **MTP speculative decoding**, **caché de 4 conversaciones** para subagentes en paralelo) sobre una **NVIDIA L4** de Google Colab usando [**Strata**](https://github.com/Niko1221/Strata), expuesto de forma segura en `http://127.0.0.1:8080/v1` vía túnel SSH y protegido por un **proxy watchdog** que apaga la VM automáticamente por inactividad o TTL máximo para no quemar Compute Units.

Pensado tanto para uso interactivo con [**Pi**](https://pi.dev) (comando de 1 palabra: `cpi`) como para actuar como **worker paralelo** orquestado por agentes como **Antigravity (Gemini 4 Neon)**, **Claude Code (Opus)** o **Codex**.

---

## Características y Números Reales (Medidos en Colab L4)

| Aspecto | Configuración por defecto / Medición real en NVIDIA L4 (24 GB VRAM, 53 GB RAM) |
| --- | --- |
| **Modelo por defecto** | `iq3s-abliterated` ([SC117/ISTA GSQ-RCO Anchor-EF v2](https://huggingface.co/SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF), 16.61 GB) + `ngram-Q8_0` (21.76 GB en RAM, 0 VRAM) |
| **Expertos en VRAM** | **100%** (`10,240 / 10,240` expertos residentes, 0 spill PCIe) |
| **Contexto** | **`262,144` tokens (256K)** con KV `int8` |
| **Visión** | **Activa** (`mmproj-Qwen4-35B-A3B-BF16.gguf`, ideal para debugging visual de juegos/UI) |
| **Concurrencia** | **`--parallel 1`** + caché de **4 conversaciones** (11.5 GiB RAM + 32 GiB SSD): 4 workers en paralelo reusan **92–99%** del prompt en cada turno *(ver [Paralelismo](#paralelismo---parallel-1-vs-4))* |
| **Razonamiento** | `off` / `low` / `high` *(default)* / `xhigh` (on-demand) |
| **Arranque en frío** | ~5–6 min (descarga de ~39.3 GB en **~1 min** si la red acompaña, verificación y preparación ~3 min, carga ~1 min; ver [etapas](bench/RESULTADOS.md#arranque-en-frío)) |
| **Prefill (warm)** | **`1,300 – 2,150 tok/s`** (11K tokens en ~5–6 s) |
| **Decode (warm)** | **`50 – 80 tok/s`** en prompts cortos; **`82 – 136 tok/s`** con 4 workers reales de 29K–48K tokens (**60 – 92%** aceptación MTP) |
| **Consumo real** | **`~2.73 CU/hora`** de reloj (según `colab usage`, diciembre 2026; ~73 h con 200 CU; agrupar 2–4 workers en una misma tanda amortiza el arranque y el idle) |
| **Auto-shutdown** | Watchdog interno: apaga Strata + libera la VM tras `20 min` idle (sin contar healthchecks) o `3 h` TTL |

---

## Arquitectura

```text
Tu PC (Linux / macOS)                                Google Colab (NVIDIA L4 · 24 GB VRAM · 53 GB RAM)
─────────────────────                                ──────────────────────────────────────────────────
  Pi (`cpi`) / Orquestador (Neon / Opus / Codex)
        │
        ▼
  http://127.0.0.1:8080/v1
        │  SSH Tunnel (-L 8080:127.0.0.1:8082)
        ▼
  colab ssh --proxy-mode ──────────────────────────► watchdog_proxy.py (127.0.0.1:8082)
                                                       ├─ Streaming SSE sin buffering
                                                       ├─ Ignora GET /v1/models, /metrics, /health
                                                       ├─ Idle 20m / Hard TTL 3h -> strata --stop + unassign
                                                       ▼
                                                     Strata Server (127.0.0.1:8081)
                                                       ├─ 10,240/10,240 expertos en VRAM (IQ3_S)
                                                       ├─ PLE ngram-Q8_0 (20.3 GiB en RAM, 0 VRAM)
                                                       ├─ MTP (--draft-vocab latin)
                                                       └─ Visión (mmproj-BF16) · 256K ctx · caché 4 conversaciones
```

> **¿Por qué el watchdog escucha en `:8082` dentro de Colab?** Porque Colab ocupa internamente su puerto `8080` para Jupyter. El túnel SSH mapea `127.0.0.1:8080 (tu PC) -> 127.0.0.1:8082 (Colab)`, así todos tus clientes locales siguen apuntando a `http://127.0.0.1:8080/v1`.

---

## Instalación Rápida (Linux / macOS)

> **Requisitos:** Python 3.10+, `ssh`, `curl` y una cuenta de Google Colab con Compute Units (Colab Pro / Pay-As-You-Go) para acceder a GPU **L4** (o `A100`/`G4`). `google-colab-cli` soporta Linux y macOS (en Windows usar WSL2).

```bash
git clone https://github.com/PrivacyPolicy404/colab-qwen4-strata.git
cd colab-qwen4-strata
./setup.sh
```

`./setup.sh` automáticamente:
1. Crea `.venv/` e instala `google-colab-cli` + `aiohttp` + `pysocks`.
2. Copia `config.env.example` → `config.env` (gitignored).
3. Verifica (o genera) tu clave SSH `~/.ssh/id_ed25519` requerida por `colab ssh`.
4. Instala el comando **`cpi`** en `~/.local/bin/cpi`.
5. Si tenés **Pi**, registra el provider `colab-strata` en `~/.pi/agent/models.json` (256K, visión, `off`/`low`/`high`/`xhigh`).
6. Instala la skill **`colab-qwen4-strata`** y la guía global para orquestadores (`~/.agents/skills/`, Claude Code, Codex, Antigravity, Pi).
7. Corre la suite de tests locales del watchdog (`test_watchdog_proxy.py`).

### Autenticación de una sola vez
1. Iniciá sesión OAuth con tu cuenta de Google Colab:
   ```bash
   ./.venv/bin/colab usage
   ```
2. **Solo si es la primera vez que usás GPU paga en esa cuenta:** abrí [https://colab.research.google.com/#create=true](https://colab.research.google.com/#create=true), elegí **Entorno de ejecución → Cambiar tipo de entorno → GPU L4**, hacé clic en **Conectar** una vez para aceptar los términos/inicialización de GPU, y luego **Desconectar y eliminar entorno de ejecución**. *(Sin ese paso inicial, el endpoint CLI de Colab puede devolver `HTTP 503` al pedir GPUs pagas.)*
3. *(Opcional)* Editá `config.env` para agregar un `HF_TOKEN` gratuito de Hugging Face (evita rate-limits en descargas).

---

## Uso Diario

### 1. Cómo funciona `cpi` (Pi + Colab L4 en un comando)

`setup.sh` instala el comando **`cpi`** en `~/.local/bin/cpi` y registra el provider `colab-strata` en `~/.pi/agent/models.json`. Está diseñado para que nunca tengas que abrir dos terminales ni acordarte puertos o nombres de modelo:

```bash
cpi                       # Prende la L4 si no está activa, espera a que cargue y abre Pi listo
cpi -c                    # Igual, retomando tu última sesión de Pi en el directorio actual
cpi --thinking xhigh      # Arranca directamente en nivel de razonamiento xhigh
cpi @captura.png          # Abre Pi adjuntando una captura de pantalla para debugging visual
```

**Qué hace `cpi` paso a paso por detrás:**
1. **Chequea si el servidor ya está vivo** en `http://127.0.0.1:8080/v1/models`.
   * Si ya está encendido (por ejemplo, cerraste Pi hace 5 minutos y lo volvés a abrir), **abre Pi al instante (0 segundos)**.
   * Si no está encendido, lanza `./launch_local.sh` desacoplado en segundo plano (en su propia sesión, log en `/tmp/colab-qwen4-strata.log`), te muestra el progreso en vivo (descarga + carga de Strata en la L4, ~5–6 min en frío) y espera a que el endpoint responda.
2. **Abre Pi automáticamente** con `--model colab-strata/qwen4-35b-a3b-gsq-rco-iq3_s` seleccionado (**256K ctx**, **visión activa**, **MTP**, niveles `off` / `low` / `high` / `xhigh` alternables con `Shift+Tab`).
3. **Al salir de Pi**, te pregunta:
   `[cpi] ¿Apagar la VM de Colab ('qwen4-strata-l4') ahora? [s/N]`
   * **`N` (Enter, default):** deja la L4 viva para que reabrir `cpi` sea instantáneo; si te olvidás, el watchdog interno la apaga sola a los **20 min** de inactividad (o **3 h** TTL).
   * **`s`:** corta el túnel local y ejecuta `colab stop -s qwen4-strata-l4` de inmediato para no gastar un solo minuto extra de Compute Units.

---

### 2. Skills y Reglas Globales para Orquestadores (Antigravity / Claude Code / Codex / Pi)

La mayor ventaja de este setup es usar **Qwen4-35B-A3B en Colab L4 como worker paralelo** dirigido por un orquestador principal (por ejemplo **Gemini 4 Neon / Antigravity**, **Claude Opus / Claude Code**, **Codex** o **Pi**).

Para que **cualquier agente en cualquier proyecto de tu PC** sepa que tiene este recurso disponible y cómo usarlo sin quemar Compute Units, `./setup.sh` instala las instrucciones **a nivel global** (usando *progressive disclosure*, sin inflar el contexto):

| Qué instala `./setup.sh` | Ruta global | Para qué sirve |
| --- | --- | --- |
| **Skill operativa (runbook completo)** | `~/.agents/skills/colab-qwen4-strata/SKILL.md` | Procedimiento exacto con tu ruta local real: cómo verificar `:8080`, prender la L4 (y qué hacer ante `HTTP 503`), despachar subagentes en paralelo, reiniciar Strata sin perder la VM, usar visión y apagar con `colab stop`. |
| **Symlinks de la skill por agente** | `~/.claude/skills/colab-qwen4-strata`<br>`~/.codex/skills/colab-qwen4-strata`<br>`~/.pi/agent/skills/colab-qwen4-strata` | Permite que Claude Code, Codex, Pi y Antigravity (que lee `~/.agents/skills/` nativamente) descubran y carguen la skill bajo demanda desde cualquier repositorio. |
| **Regla global liviana (~1.3 KB)** | `~/.agents/AGENTS.md` | Avisa al orquestador que existe el worker en Colab L4, sus reglas clave de eficiencia y que debe activar la skill `colab-qwen4-strata` antes de operarlo. |
| **Enlaces globales por agente** | `~/.gemini/config/GEMINI.md` *(Antigravity)*<br>`~/.claude/CLAUDE.md` *(Claude Code)*<br>`~/.codex/AGENTS.md` *(Codex)*<br>`~/.pi/agent/AGENTS.md` *(sección agregada)* | Hace que el orquestador conozca el recurso automáticamente en cualquier carpeta sin tocar los `AGENTS.md` de cada proyecto *(nunca sobrescribe archivos globales ya existentes)*. |

> **Si instalás otro agente después** (por ejemplo Claude Code o Codex), volvé a correr `./setup.sh --skip-venv --yes` para crear automáticamente los symlinks globales faltantes.

**Cómo aprovecha un orquestador esta skill global:**
* **No enciende la L4 para trivialidades:** evita pagar ~5–6 min de arranque en frío por una sola pregunta corta.
* **Despacha 2 a 4 workers en la misma tanda:** como Colab cobra por **tiempo de reloj (~2.73 CU/h)** y no por tokens, agrupar subtareas evita pagar arranques e idle repetidos. Strata atiende un turno a la vez pero mantiene las 4 conversaciones en caché, así que los turnos de cada worker son cortos (prefill <2 s, decode 80–135 tok/s). Preferir workers **interactivos** (por ejemplo `pi` en terminales persistentes como Herdr `hc run --bg`) sobre `pi -p` one-shot, para que queden visibles y reusen su caché.
* **Calibra el esfuerzo (`reasoning_effort`):** manda `low` para tareas mecánicas (logs, búsquedas, describir capturas simples), `high` para coding/debugging normal y `xhigh` solo on-demand en bugs difíciles.
* **Debugging visual automatizado:** puede pasar capturas de pantalla (`@captura.png` en Pi o `image_url` base64 en OpenAI API, idealmente ≤ 1080p) para detectar artefactos de UI o videojuegos.
* **Cierra la VM al terminar el bloque:** ejecuta `colab stop -s qwen4-strata-l4` en lugar de dejar corriendo los 20 min de idle del watchdog.

---

### 3. Solo servidor + túnel SSH (sin abrir Pi)
```bash
./launch_local.sh
```
Expone:
* **OpenAI Base URL:** `http://127.0.0.1:8080/v1` (API key dummy: `strata`)
* **Anthropic Base URL:** `http://127.0.0.1:8080`
* **Watchdog status:** `http://127.0.0.1:8080/_watchdog/status` *(no resetea el timer de inactividad)*
* **Métricas Strata:** `http://127.0.0.1:8080/metrics` *(no resetea el timer de inactividad)*

Al presionar `Ctrl+C`, cierra el túnel y pregunta si apagar la VM (`colab stop -s qwen4-strata-l4`).

### 4. Probar con `curl` (streaming)
```bash
curl -N http://127.0.0.1:8080/v1/chat/completions \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer strata" \
  -d '{
    "model": "qwen4-35b-a3b-gsq-rco-iq3_s",
    "stream": true,
    "reasoning_effort": "high",
    "temperature": 1.0,
    "top_p": 0.95,
    "messages": [{"role": "user", "content": "Respondé en una línea: ¿qué es speculative decoding?"}]
  }'
```

---

## Personalización (`config.env`)

Todas las variables son configurables en `config.env` o por entorno al ejecutar `./launch_local.sh`:

| Variable | Default | Descripción |
| --- | --- | --- |
| `MODEL_PACK` | `iq3s-abliterated` | `iq3s-abliterated`, `iq3xxs-abliterated`, `iq3s`, `iq3xxs`, `balanced`, `balanced-v3`, `compact-v3` |
| `COLAB_GPU` | `L4` | Acelerador en Colab (`L4`, `A100`, `G4`, `H100`, `T4`) |
| `CONTEXT_LEN` | `262144` | Ventana de contexto (`65536`, `131072`, `262144`, etc.) |
| `KV_FORMAT` | `int8` | Formato KV cache (`int8`, `k8v4`, `q4_0`, `fp16`) |
| `PLE_QUANT` | `q8` | Tabla n-gram PLE en RAM (`q8` = 21.8 GB; `bf16` = 41 GB en GGUF; `q4` = 11.5 GB en `.strata`) |
| `STRATA_VISION` | `on` | `on` (descarga `mmproj-BF16` 0.90 GB) o `off` |
| `STRATA_PARALLEL` | `1` | Requests activos a la vez (`1` recomendado en L4; `4` rinde más con varios agentes de muchos turnos, ver [Paralelismo](#paralelismo---parallel-1-vs-4)) |
| `STRATA_BATCH_MTP` | `0` | Activa MTP en los slots batch cuando `STRATA_PARALLEL > 1` (no medido con la config actual) |
| `STRATA_KV_STREAMING` | *(vacío)* | `kv-resident` del motor: `off` = todo el KV en VRAM, `N` = celdas por capa en VRAM. Vacío = decide Strata con 1 slot, `off` con más de 1 |
| `STRATA_EFFORT` | `high` | Esfuerzo por defecto si el cliente no envía `reasoning_effort` (`off`, `low`, `high`, `xhigh`) |
| `STRATA_DRAFT_VOCAB` | `latin` | Vocabulario del draft head MTP (`latin`, `en`, `cjk`, etc.) |
| `STRATA_VERSION` | `0.2.32` | Release de Strata (trae el motor `0.1.81`); `latest` = el último |
| `HF_REVISIONS` | `pinned` | `pinned` = commits fijos de los repos de Hugging Face; `main` = lo último |
| `IDLE_TIMEOUT_MIN` | `20` | Minutos sin inferencia para apagar automáticamente |
| `HARD_TTL_HOURS` | `3` | Tope máximo de vida de la VM desde el arranque |
| `COLAB_ASSIGN_PROXY` | `auto` | Proxy solo para `colab new`: `auto` usa un SOCKS5 en `127.0.0.1:1080` si existe; `off` o una URL `socks5h://...` |
| `COLAB_CLI_ASSIGN_RETRIES` | `3` | Reintentos de `colab new` ante `HTTP 502/503/504` |
| `COLAB_CLI_RETRY_BACKOFF` | `10` | Backoff base en segundos (exponencial: 10, 20, 40). No bajarlo mucho |

### Parámetros de Sampling Recomendados (Qwen4-35B-A3B)
* **Thinking Mode (coding / agentes):** `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`, `presence_penalty=0.0`, `repetition_penalty=1.0`.
* **Non-thinking Mode (`reasoning_effort: "none"`):** `temperature=0.7`, `top_p=0.80`, `top_k=20`, `presence_penalty=1.5`.

---

## Estructura del Repositorio

```text
colab-qwen4-strata/
├── setup.sh                              # Instalador local todo-en-uno (.venv, cpi, Pi, skills)
├── launch_local.sh                       # Levanta L4 en Colab, sube scripts, abre túnel SSH y sincroniza métricas
├── colab_bootstrap.sh                    # Corre en Colab: instala Strata, baja modelo + PLE + mmproj y lanza watchdog
├── watchdog_proxy.py                     # Proxy HTTP/SSE sin buffering con idle timeout, hard TTL y runtime.unassign()
├── cpi                                   # Launcher 1-comando para abrir Pi conectado al modelo de Colab
├── strata_metrics_sync.py                # Sincronizador opcional de /metrics hacia llama-panel (metrics.sqlite)
├── config.env.example                    # Plantilla de variables configurables
├── test_watchdog_proxy.py                # Tests locales con mock del backend
├── examples/pi-models.json               # Configuración de provider colab-strata para Pi
├── skills/colab-qwen4-strata/SKILL.md    # Skill operativa para orquestadores
├── agents/AGENTS.md                      # Regla global liviana para orquestadores
└── LICENSE                               # MIT
```

---

## Tests y Troubleshooting

Correr tests locales del watchdog y parser de métricas:
```bash
./.venv/bin/python -m unittest discover -s . -p "test_*.py" -v
```

### `HTTP 503` al crear la L4 (bug conocido de `google-colab-cli`)

`colab new` hace `POST /tun/m/assign`, y el frontend de Google corta esa request a los **~30.3 s** con una página HTML `503`. Si la asignación de la L4 tarda más (pasa sobre todo en horas pico), el CLI falla **aunque la misma cuenta conecte una L4 en ~10 s desde el navegador**. No es tu red, ni tu VPN, ni tu cuenta: está reportado upstream ([googlecolab/google-colab-cli#292](https://github.com/googlecolab/google-colab-cli/issues/292), [#273](https://github.com/googlecolab/google-colab-cli/issues/273)) y se resolvería cuando el CLI migre `assign()` a la Public API asíncrona (`colaboratory.googleapis.com/v1beta/runtimes`). Hasta diciembre 2026 la última versión en PyPI es `0.8.1` y todavía usa `/tun/m/assign`.

**Qué hacer:**
1. `launch_local.sh` ya reintenta 3 veces con backoff 10/20/40 s. Si sigue fallando, **no** pongas loops agresivos: reintentos rápidos contra `/tun/m/assign` pueden gatillar rate-limit temporal de la cuenta.
2. **Rescate en 10 s (auto-adopción):** abrí [colab.research.google.com](https://colab.research.google.com), elegí **Entorno de ejecución → Cambiar tipo → GPU L4** y **Conectar**. Después volvé a correr `./launch_local.sh` (o `cpi`): detecta la L4 activa en tu cuenta (`GET /tun/m/assignments` trae endpoint + token), la registra como `qwen4-strata-l4` y sigue igual que siempre. Podés cerrar la pestaña del navegador **sin** "Desconectar y eliminar": `colab stop` y el watchdog la apagan como a cualquier otra sesión.
3. *(Opcional)* `COLAB_ASSIGN_PROXY` permite sacar solo la asignación por otra salida de red (SOCKS5 en `127.0.0.1:1080`, por ejemplo `ssh -N -R 1080 <esta-maquina>` desde otra PC). Ojo: VPNs corporativas en *split tunnel* (Cloudflare One/WARP, etc.) normalmente **no** cambian la salida hacia Google, así que no ayudan con este 503.
4. Si es la **primera vez** que la cuenta usa GPU paga, conectá una L4 una vez desde el navegador para aceptar los términos.

### Paralelismo: `--parallel 1` vs `4`

Medido en la L4 el 2026-12-15 con `CONTEXT_LEN=262144`, KV `int8`, 4 chats simultáneos y 400 tokens de salida por chat (servidor en caliente; detalle en [`bench/RESULTADOS.md`](bench/RESULTADOS.md)):

| Caso (4 chats a la vez) | `STRATA_PARALLEL=1` *(default)* | `STRATA_PARALLEL=4` |
| --- | --- | --- |
| **Prompts nuevos de 12–18K:** tiempo hasta terminar los 4 | **46 s** | 107 s |
| **Prompts nuevos de ~1K:** tiempo hasta terminar los 4 | **23 s** | 41 s |
| **Turno siguiente (contexto en caché):** tiempo hasta terminar los 4 | 23 s | **15 s** |
| **Turno siguiente:** primer token | 1.5–18 s (hacen cola) | **1–3 s** |
| **Turno siguiente:** decode por chat / total | 76–87 / ~70 tok/s | 29–34 / **~108 tok/s** |
| VRAM libre tras la carga | 5.4 GiB | 2.0 GiB |

* **`1`** conviene para una sola tarea, o para workers que arrancan juntos con prompts largos o leen mucho contexto nuevo.
* **`4`** conviene para varios agentes de muchos turnos cortos sobre contexto ya cacheado, o si importa que ninguno espere a otro. Se activa con `STRATA_PARALLEL=4` (dejar `STRATA_BATCH_MTP=0`).

**Por qué antes `4` caía a 2–7 tok/s por chat:** con 256K de contexto en 24 GB, Strata agrega `--kv-resident 32768` (streaming de KV por PCIe), que desactiva el KV elástico por slot y la atención fusionada. `colab_bootstrap.sh` ahora pasa `kv-resident=off`, `STRATA_SLOT_KV_ELASTIC=1`, `STRATA_BATCH_ATTN_ROWS=1` y `STRATA_BATCH_GDN_GROUPS=1` cuando `STRATA_PARALLEL > 1`. El límite que queda es leer prompts nuevos mientras otros chats generan. `no-prefill-borrow` no lo mejoró.

> [!NOTE]
> Con Strata `0.2.32` / engine `0.1.81`, `strata launch` imprime `[!] Qwen4-35B-A3B answers one request at a time here, so --parallel 4 is not used`, pero el engine **sí** arma los 4 slots. Verificá `batch_slots` en `/metrics` en vez de confiar en ese cartel.

### Versiones fijas

Cada arranque instala las mismas versiones con las que se midió: Strata `0.2.32` con motor `0.1.81`, los commits de los repos del modelo y los paquetes de Python (`PIP_DEPS` en `colab_bootstrap.sh`, y `setup.sh` en tu PC). Las mejoras de Strata no llegan solas. Para subir de versión:

1. Probá con `STRATA_VERSION=latest` (y `HF_REVISIONS=main` si cambió el modelo).
2. Corré `bench/bench_parallel.py` y compará con `bench/RESULTADOS.md`. El modo de varios slots usa variables internas del motor, así que es lo primero que puede romperse.
3. Si anda bien, actualizá `STRATA_VERSION` y los commits de `hf_revision()`.

### Reiniciar Strata sin perder la VM (ni volver a bajar los ~39 GB)

Para cambiar flags de Strata con la L4 ya prendida:
1. Cortá `launch_local.sh` con `Ctrl+C` y respondé **`n`** a "¿Apagar la VM?".
2. `./.venv/bin/colab restart-kernel -s qwen4-strata-l4` (libera el bootstrap viejo; el disco `/content/models` queda intacto).
3. Editá `config.env` y volvé a correr `./launch_local.sh`: reutiliza la sesión, saltea la descarga y recarga el modelo en ~2–3 min.

### Otros

* **Fallback sin SSH (`cloudflared`):** si una red corporativa bloquea WebSockets SSH, podés exponer `http://127.0.0.1:8082` desde Colab con un Quick Tunnel de `cloudflared` *(menos seguro que el túnel SSH local; usar solo como fallback)*.
* **Privacidad:** `config.env` está en `.gitignore`; nunca commitees `HF_TOKEN`. Al correr en una cuenta personal de Google Colab, usalo para proyectos personales o código sin restricciones corporativas estrictas.
