#!/usr/bin/env bash
# launch_local.sh — Ejecuta en tu PC local
# 1. Carga config.env (o defaults).
# 2. Verifica google-colab-cli y autenticación.
# 3. Levanta una sesión GPU L4 en Colab, sube colab_bootstrap.sh y watchdog_proxy.py, y arranca el servidor.
# 4. Abre túnel SSH local 127.0.0.1:${PROXY_PORT} -> remote:127.0.0.1:${PROXY_PORT}.
# 5. Al recibir SIGINT/SIGTERM, cierra el túnel y pregunta si apagar la VM (colab stop).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 1. Cargar variables desde config.env si existe
if [[ -f "${SCRIPT_DIR}/config.env" ]]; then
  echo "[local] Cargando configuración desde ${SCRIPT_DIR}/config.env"
  set -a
  # shellcheck disable=SC1091
  source "${SCRIPT_DIR}/config.env"
  set +a
fi

IDLE_TIMEOUT_MIN="${IDLE_TIMEOUT_MIN:-20}"
HARD_TTL_HOURS="${HARD_TTL_HOURS:-3}"
MODEL_PACK="${MODEL_PACK:-iq3s-abliterated}"
CONTEXT_LEN="${CONTEXT_LEN:-262144}"
KV_FORMAT="${KV_FORMAT:-int8}"
PLE_QUANT="${PLE_QUANT:-q8}"
STRATA_VISION="${STRATA_VISION:-on}"
STRATA_DRAFT_VOCAB="${STRATA_DRAFT_VOCAB:-latin}"
STRATA_PARALLEL="${STRATA_PARALLEL:-1}"
STRATA_BATCH_MTP="${STRATA_BATCH_MTP:-0}"
STRATA_EFFORT="${STRATA_EFFORT:-high}"
STRATA_KV_STREAMING="${STRATA_KV_STREAMING:-}"
STRATA_PORT="${STRATA_PORT:-8081}"
PROXY_PORT="${PROXY_PORT:-8080}"
REMOTE_PROXY_PORT="${REMOTE_PROXY_PORT:-8082}"
HF_TOKEN="${HF_TOKEN:-}"
STRATA_VERSION="${STRATA_VERSION:-0.2.32}"
HF_REVISIONS="${HF_REVISIONS:-pinned}"
COLAB_SESSION="${COLAB_SESSION:-qwen4-strata-l4}"
COLAB_GPU="${COLAB_GPU:-L4}"
COLAB_ASSIGN_PROXY="${COLAB_ASSIGN_PROXY:-auto}"
STRATA_EXTRA_ARGS="${STRATA_EXTRA_ARGS:-}"
REMOTE_DIR="/content/colab-qwen4-strata"

# 2. Verificar google-colab-cli (incluyendo .venv local si existe)
export PATH="${SCRIPT_DIR}/.venv/bin:${HOME}/.local/bin:${PATH}"
if ! command -v colab >/dev/null 2>&1; then
  echo "[local] ERROR: 'colab' (google-colab-cli) no está instalado en PATH." >&2
  echo "[local] Instalalo con: pip install google-colab-cli  (o: uv tool install google-colab-cli)" >&2
  exit 1
fi

COLAB_BIN="$(readlink -f "$(command -v colab)")"  # resuelve symlinks: el python del venv está al lado
echo "[local] Usando google-colab-cli: ${COLAB_BIN} ($("${COLAB_BIN}" version 2>/dev/null || echo 'ok'))"

# Verificar clave SSH requerida por `colab ssh --proxy-mode`
if [[ ! -f "${HOME}/.ssh/id_ed25519.pub" && ! -f "${HOME}/.ssh/id_ecdsa.pub" ]]; then
  echo "[local] ERROR: 'colab ssh' requiere ~/.ssh/id_ed25519.pub o ~/.ssh/id_ecdsa.pub." >&2
  echo "[local] Generá una con: ssh-keygen -t ed25519 -N '' -f ~/.ssh/id_ed25519" >&2
  exit 1
fi

# Verificar que la sesión de autenticación funcione
if ! "${COLAB_BIN}" sessions >/dev/null 2>&1; then
  echo "[local] ERROR: google-colab-cli no está autenticado o falló 'colab sessions'." >&2
  echo "[local] Ejecutá primero: colab usage  (o: colab sessions) para completar OAuth en el navegador." >&2
  exit 1
fi

TUNNEL_PID=""
REMOTE_PID=""
METRICS_PID=""
CLEANED_UP=0

stop_local_procs() {
  if [[ -n "${METRICS_PID}" ]] && kill -0 "${METRICS_PID}" 2>/dev/null; then
    kill "${METRICS_PID}" 2>/dev/null || true
    wait "${METRICS_PID}" 2>/dev/null || true
  fi
  if [[ -n "${TUNNEL_PID}" ]] && kill -0 "${TUNNEL_PID}" 2>/dev/null; then
    kill "${TUNNEL_PID}" 2>/dev/null || true
    wait "${TUNNEL_PID}" 2>/dev/null || true
  fi
  if [[ -n "${REMOTE_PID}" ]] && kill -0 "${REMOTE_PID}" 2>/dev/null; then
    kill "${REMOTE_PID}" 2>/dev/null || true
    wait "${REMOTE_PID}" 2>/dev/null || true
  fi
}

handle_interrupt() {
  if [[ "${CLEANED_UP}" -eq 1 ]]; then
    return
  fi
  CLEANED_UP=1
  echo ""
  echo "[local] Señal de cierre recibida. Cerrando túnel SSH..."
  stop_local_procs

  if [[ -t 0 ]]; then
    read -r -p "[local] ¿Apagar la VM de Colab ('colab stop -s ${COLAB_SESSION}') ahora? [S/n] " answer || answer="S"
    case "${answer:-S}" in
      [Nn]*)
        echo "[local] VM '${COLAB_SESSION}' dejada activa (el watchdog interno la apagará tras ${IDLE_TIMEOUT_MIN} min idle o ${HARD_TTL_HOURS} h TTL)."
        ;;
      *)
        echo "[local] Apagando VM '${COLAB_SESSION}'..."
        "${COLAB_BIN}" stop -s "${COLAB_SESSION}" || true
        ;;
    esac
  else
    echo "[local] Terminal no interactiva: apagando VM '${COLAB_SESSION}' por seguridad..."
    "${COLAB_BIN}" stop -s "${COLAB_SESSION}" || true
  fi
  exit 0
}

trap handle_interrupt INT TERM

# Uso: run_with_timeout SEGUNDOS COMANDO [ARGS...]
run_with_timeout() {
  python3 -c 'import os, signal, sys; signal.alarm(int(sys.argv[1])); os.execvp(sys.argv[2], sys.argv[2:])' "$@"
}

resolve_assign_proxy() {
  case "${COLAB_ASSIGN_PROXY}" in
    ""|none|off|NONE|OFF)
      return 0
      ;;
    auto|AUTO)
      if run_with_timeout 1 bash -c 'exec 3<>/dev/tcp/127.0.0.1/1080' 2>/dev/null; then
        echo "socks5h://127.0.0.1:1080"
      fi
      ;;
    *)
      echo "${COLAB_ASSIGN_PROXY}"
      ;;
  esac
}

adopt_existing_runtime() {
  local colab_py
  colab_py="$(dirname "${COLAB_BIN}")/python"
  if [[ ! -x "${colab_py}" ]]; then
    colab_py="python3"
  fi
  "${colab_py}" - "${COLAB_SESSION}" "${COLAB_GPU}" <<'PYEOF'
import sys
try:
    from colab_cli.common import state
    from colab_cli.state import SessionState
except Exception:
    sys.exit(2)

session_name = sys.argv[1]
target_gpu = sys.argv[2].upper()

local_sessions, assignments = state.sync_sessions()
if session_name in local_sessions:
    print(f"EXISTING:{local_sessions[session_name].endpoint}")
    sys.exit(0)

tracked = {s.endpoint for s in local_sessions.values()}
for a in assignments:
    if a.endpoint in tracked:
        continue
    if a.accelerator.value.upper() == target_gpu:
        s = SessionState(
            name=session_name,
            token=a.runtime_proxy_info.token,
            url=a.runtime_proxy_info.url,
            endpoint=a.endpoint,
            token_expires_at=a.runtime_proxy_info.expires_at(),
            variant=a.variant.name,
            accelerator=a.accelerator.value,
            machine_shape=a.machine_shape.name,
        )
        state.store.add(s)
        state.history.log_event(
            session_name,
            "session_created",
            {
                "endpoint": a.endpoint,
                "variant": a.variant.name,
                "accelerator": a.accelerator.value,
                "machine_shape": a.machine_shape.name,
                "adopted": True,
            },
        )
        print(f"ADOPTED:{a.endpoint}")
        sys.exit(0)

sys.exit(2)
PYEOF
}

# 3. Provisionar (o reutilizar/adoptar) instancia GPU (${COLAB_GPU})
echo "[local] Verificando sesión Colab '${COLAB_SESSION}' (GPU ${COLAB_GPU})..."
ADOPT_STATUS="$(adopt_existing_runtime 2>/dev/null || true)"
if [[ "${ADOPT_STATUS}" == EXISTING:* ]]; then
  echo "[local] Sesión '${COLAB_SESSION}' ya existe (${ADOPT_STATUS#EXISTING:}); reutilizando."
elif [[ "${ADOPT_STATUS}" == ADOPTED:* ]]; then
  echo "[local] Runtime ${COLAB_GPU} activo encontrado en tu cuenta (${ADOPT_STATUS#ADOPTED:}); adoptado como '${COLAB_SESSION}'."
else
  echo "[local] Creando nueva sesión '${COLAB_SESSION}' con GPU ${COLAB_GPU}..."
  ASSIGN_PROXY="$(resolve_assign_proxy)"
  ASSIGN_RETRIES="${COLAB_CLI_ASSIGN_RETRIES:-3}"
  RETRY_BACKOFF="${COLAB_CLI_RETRY_BACKOFF:-10}"
  if [[ -n "${ASSIGN_PROXY}" ]]; then
    echo "[local] Usando proxy para asignación GPU: ${ASSIGN_PROXY}"
    if ! COLAB_CLI_ASSIGN_RETRIES="${ASSIGN_RETRIES}" COLAB_CLI_RETRY_BACKOFF="${RETRY_BACKOFF}" \
      HTTPS_PROXY="${ASSIGN_PROXY}" HTTP_PROXY="${ASSIGN_PROXY}" ALL_PROXY="${ASSIGN_PROXY}" \
      "${COLAB_BIN}" new -s "${COLAB_SESSION}" --gpu "${COLAB_GPU}"; then
      echo "[local] TIP: Si /tun/m/assign sigue devolviendo 503 (>30s), conectá una ${COLAB_GPU} en https://colab.research.google.com y relanzá launch_local.sh (la adopta automáticamente)." >&2
      exit 1
    fi
  else
    if ! COLAB_CLI_ASSIGN_RETRIES="${ASSIGN_RETRIES}" COLAB_CLI_RETRY_BACKOFF="${RETRY_BACKOFF}" \
      "${COLAB_BIN}" new -s "${COLAB_SESSION}" --gpu "${COLAB_GPU}"; then
      echo "[local] TIP: Si /tun/m/assign sigue devolviendo 503 (>30s), conectá una ${COLAB_GPU} en https://colab.research.google.com y relanzá launch_local.sh (la adopta automáticamente)." >&2
      exit 1
    fi
  fi
  sleep 5
fi

SSH_PROXY_CMD="${COLAB_BIN} ssh --proxy-mode --force -s ${COLAB_SESSION}"
SSH_OPTS=(
  -o "ProxyCommand=${SSH_PROXY_CMD}"
  -o "StrictHostKeyChecking=no"
  -o "UserKnownHostsFile=/dev/null"
  -o "ServerAliveInterval=30"
  -o "ServerAliveCountMax=3"
  -o "LogLevel=ERROR"
)

# 4. Subir archivos necesarios al runtime de Colab (con reintento breve si el kernel recién arranca)
echo "[local] Creando directorio remoto ${REMOTE_DIR} y subiendo scripts..."
exec_with_retry() {
  local attempt=1
  while [[ ${attempt} -le 4 ]]; do
    if run_with_timeout 25 "${COLAB_BIN}" exec -s "${COLAB_SESSION}" --timeout 20 <<< "$1" >/dev/null 2>&1; then
      return 0
    fi
    echo "[local] Esperando que el kernel de Colab termine de iniciar (intento ${attempt}/4)..."
    sleep 3
    attempt=$((attempt + 1))
  done
  run_with_timeout 30 "${COLAB_BIN}" exec -s "${COLAB_SESSION}" --timeout 25 <<< "$1" >/dev/null
}

exec_with_retry "import os; os.makedirs('${REMOTE_DIR}', exist_ok=True)"

# Generar config.env temporal con los valores efectivos (sin exponer HF_TOKEN en la línea de comandos)
TMP_ENV="$(mktemp)"
chmod 600 "${TMP_ENV}"
cat > "${TMP_ENV}" <<EOF
IDLE_TIMEOUT_MIN=${IDLE_TIMEOUT_MIN}
HARD_TTL_HOURS=${HARD_TTL_HOURS}
MODEL_PACK=${MODEL_PACK}
CONTEXT_LEN=${CONTEXT_LEN}
KV_FORMAT=${KV_FORMAT}
PLE_QUANT=${PLE_QUANT}
STRATA_VISION=${STRATA_VISION}
STRATA_DRAFT_VOCAB=${STRATA_DRAFT_VOCAB}
STRATA_PARALLEL=${STRATA_PARALLEL}
STRATA_BATCH_MTP=${STRATA_BATCH_MTP}
STRATA_EFFORT=${STRATA_EFFORT}
STRATA_KV_STREAMING=${STRATA_KV_STREAMING}
STRATA_PORT=${STRATA_PORT}
PROXY_PORT=${PROXY_PORT}
REMOTE_PROXY_PORT=${REMOTE_PROXY_PORT}
HF_TOKEN=${HF_TOKEN}
STRATA_VERSION=${STRATA_VERSION}
HF_REVISIONS=${HF_REVISIONS}
PLE_EN_RAM=${PLE_EN_RAM:-auto}
PREPARED_REPO=${PREPARED_REPO-genericomab/qwen4-iq3s-abliterated-strata}
STRATA_EXTRA_ARGS=$(printf '%q' "${STRATA_EXTRA_ARGS}")
EOF

"${COLAB_BIN}" upload -s "${COLAB_SESSION}" "${SCRIPT_DIR}/colab_bootstrap.sh" "${REMOTE_DIR}/colab_bootstrap.sh"
"${COLAB_BIN}" upload -s "${COLAB_SESSION}" "${SCRIPT_DIR}/watchdog_proxy.py" "${REMOTE_DIR}/watchdog_proxy.py"
"${COLAB_BIN}" upload -s "${COLAB_SESSION}" "${TMP_ENV}" "${REMOTE_DIR}/config.env"
rm -f "${TMP_ENV}"

exec_with_retry "import os; os.chmod('${REMOTE_DIR}/colab_bootstrap.sh', 0o755); os.chmod('${REMOTE_DIR}/watchdog_proxy.py', 0o755); os.chmod('${REMOTE_DIR}/config.env', 0o600)"

# 5. Ejecutar colab_bootstrap.sh dentro del kernel de Colab (via colab exec --timeout 0)
#    streameando stdout/stderr en tiempo real y llamando a runtime.unassign() al apagarse limpiamente.
echo "[local] Arrancando bootstrap + Strata + watchdog en Colab..."
"${COLAB_BIN}" exec -s "${COLAB_SESSION}" --timeout 0 <<PYEOF &
import subprocess
proc = subprocess.Popen(
    ["bash", "${REMOTE_DIR}/colab_bootstrap.sh"],
    stdout=subprocess.PIPE,
    stderr=subprocess.STDOUT,
    text=True,
    bufsize=1,
)
assert proc.stdout is not None
for line in proc.stdout:
    print(line, end="", flush=True)
rc = proc.wait()
print(f"[colab-kernel] colab_bootstrap.sh finalizó con código {rc}", flush=True)
if rc == 0:
    try:
        from google.colab import runtime
        runtime.unassign()
    except Exception as exc:
        print(f"[colab-kernel] runtime.unassign() fallback: {exc}", flush=True)
else:
    raise SystemExit(rc)
PYEOF
REMOTE_PID=$!

# 6. Abrir túnel SSH local 127.0.0.1:${PROXY_PORT} -> remote 127.0.0.1:${REMOTE_PROXY_PORT}
echo "[local] Abriendo túnel SSH: 127.0.0.1:${PROXY_PORT} -> Colab:127.0.0.1:${REMOTE_PROXY_PORT}..."
ssh "${SSH_OPTS[@]}" -N -o "ExitOnForwardFailure=yes" \
  -L "127.0.0.1:${PROXY_PORT}:127.0.0.1:${REMOTE_PROXY_PORT}" \
  root@colab &
TUNNEL_PID=$!

# Esperar hasta que el proxy en local responda (Strata descargando/cargando puede demorar unos minutos)
echo "[local] Esperando a que el endpoint http://127.0.0.1:${PROXY_PORT}/v1/models esté disponible..."
while true; do
  if ! kill -0 "${REMOTE_PID}" 2>/dev/null; then
    echo "[local] ERROR: El proceso remoto finalizó antes de levantar el endpoint." >&2
    stop_local_procs
    exit 1
  fi
  if ! kill -0 "${TUNNEL_PID}" 2>/dev/null; then
    echo "[local] ADVERTENCIA: Túnel SSH se cayó; reintentando..." >&2
    ssh "${SSH_OPTS[@]}" -N -o "ExitOnForwardFailure=yes" \
      -L "127.0.0.1:${PROXY_PORT}:127.0.0.1:${REMOTE_PROXY_PORT}" \
      root@colab &
    TUNNEL_PID=$!
  fi
  if curl -fsS --max-time 2 "http://127.0.0.1:${PROXY_PORT}/_watchdog/status" >/dev/null 2>&1 \
     && curl -fsS --max-time 2 "http://127.0.0.1:${PROXY_PORT}/v1/models" >/dev/null 2>&1; then
    break
  fi
  sleep 3
done

# Iniciar sincronización de métricas hacia llama-panel si existe ~/.cache/llama-panel (o SYNC_LLAMA_PANEL_METRICS=1)
if [[ -f "${SCRIPT_DIR}/strata_metrics_sync.py" ]] && [[ "${SYNC_LLAMA_PANEL_METRICS:-0}" == "1" || -d "${HOME}/.cache/llama-panel" ]]; then
  GPU_LABEL="$(tr '[:upper:]' '[:lower:]' <<< "${COLAB_GPU}")"
  python3 "${SCRIPT_DIR}/strata_metrics_sync.py" \
    --url "http://127.0.0.1:${PROXY_PORT}/metrics" \
    --port-label "colab-${GPU_LABEL}" \
    --model-name "qwen4-35b-a3b-${MODEL_PACK}-${GPU_LABEL}" \
    --interval 5 >/dev/null 2>&1 &
  METRICS_PID=$!
fi

echo ""
echo "================================================================"
echo "  Qwen4-35B-A3B (Strata) LISTO en tu PC local"
echo "  OpenAI Base URL : http://127.0.0.1:${PROXY_PORT}/v1"
echo "  Anthropic URL   : http://127.0.0.1:${PROXY_PORT}"
echo "  Watchdog status : http://127.0.0.1:${PROXY_PORT}/_watchdog/status"
echo "  API Key         : strata (dummy)"
echo "  Idle timeout    : ${IDLE_TIMEOUT_MIN} min | Hard TTL: ${HARD_TTL_HOURS} h"
echo "  Métricas TPS    : sincronizando hacia llama-panel (metrics.sqlite)"
echo "  Presioná Ctrl+C para cerrar el túnel y opcionalmente apagar la VM."
echo "================================================================"
echo ""

# Mantenerse activo hasta que el watchdog remoto apague el servicio o el usuario presione Ctrl+C
wait "${REMOTE_PID}" || true
CLEANED_UP=1
stop_local_procs
echo "[local] El proceso remoto finalizó (watchdog o apagado). Asegurando liberación de VM..."
"${COLAB_BIN}" stop -s "${COLAB_SESSION}" >/dev/null 2>&1 || true
echo "[local] Sesión '${COLAB_SESSION}' finalizada."
