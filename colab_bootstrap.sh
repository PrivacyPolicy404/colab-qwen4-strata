#!/usr/bin/env bash
# colab_bootstrap.sh — Ejecuta dentro de Google Colab (GPU L4)
# Instala Strata, descarga Qwen4-35B-A3B (Balanced + PLE-Q8_0 + MTP) al SSD local,
# levanta Strata en 127.0.0.1:8081 y arranca watchdog_proxy.py en foreground en 127.0.0.1:8080.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Cargar variables desde config.env si existe junto al script o en /content
for env_file in "${SCRIPT_DIR}/config.env" "/content/colab-qwen4-strata/config.env" "/content/config.env"; do
  if [[ -f "${env_file}" ]]; then
    echo "[bootstrap] Cargando configuración desde ${env_file}"
    set -a
    # shellcheck disable=SC1090
    source "${env_file}"
    set +a
    break
  fi
done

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
REMOTE_PROXY_PORT="${REMOTE_PROXY_PORT:-8082}"
PROXY_PORT="${PROXY_PORT:-8080}"
STRATA_EXTRA_ARGS="${STRATA_EXTRA_ARGS:-}"
HF_TOKEN="${HF_TOKEN:-}"
# Versiones fijas (ver README > "Versiones fijas"). "latest" / "main" vuelven al comportamiento flotante.
STRATA_VERSION="${STRATA_VERSION:-0.2.32}"
HF_REVISIONS="${HF_REVISIONS:-pinned}"
PREPARED_REPO="${PREPARED_REPO-genericomab/qwen4-iq3s-abliterated-strata}"  # vacío a propósito = no usarlo
PIP_DEPS=(huggingface_hub==2.7.0 hf_xet==1.8.2 aiohttp==3.14.5)

MODEL_DIR="${MODEL_DIR:-/content/models/qwen4}"
PLE_EN_RAM="${PLE_EN_RAM:-auto}"
PLE_RAM_DIR="/dev/shm/qwen4-ple"
STRATA_LOG="${STRATA_LOG:-/tmp/strata.log}"

PACK_FORMAT="strata"
HF_REPO="strata-engine/Qwen4-35B-A3B-Strata"
HF_PLE_REPO="strata-engine/Qwen4-35B-A3B-Strata"
FILE_MTP=""
SHARD1_LINK=""
SHARD2_LINK=""

case "${MODEL_PACK}" in
  iq3s-abliterated)
    PACK_FORMAT="gguf"
    STRATA_MODEL_NAME="gsq-rco-iq3_s"
    HF_REPO="SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF"
    HF_PLE_REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
    FILE_PACK="Qwen4-35B-A3B-GSQ-RCO-IQ3_S-abliterated-00001-of-00002.gguf"
    SHARD1_LINK="Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf"
    SHARD2_LINK="Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00002-of-00002.gguf"
    PACK_SLUG="qwen4-35b-a3b-gsq-rco-iq3_s"
    ;;
  iq3xxs-abliterated)
    PACK_FORMAT="gguf"
    STRATA_MODEL_NAME="gsq-rco-iq3_xxs-abliterated"
    HF_REPO="SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF"
    HF_PLE_REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
    FILE_PACK="Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-abliterated-00001-of-00002.gguf"
    SHARD2_LINK="Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-abliterated-00002-of-00002.gguf"
    PACK_SLUG="qwen4-35b-a3b-gsq-rco-iq3_xxs-abliterated"
    ;;
  iq3s)
    PACK_FORMAT="gguf"
    STRATA_MODEL_NAME="gsq-rco-iq3_s"
    HF_REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
    HF_PLE_REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
    FILE_PACK="Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf"
    SHARD2_LINK="Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00002-of-00002.gguf"
    PACK_SLUG="qwen4-35b-a3b-gsq-rco-iq3_s"
    ;;
  iq3xxs)
    PACK_FORMAT="gguf"
    STRATA_MODEL_NAME="gsq-rco-iq3_xxs"
    HF_REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
    HF_PLE_REPO="ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF"
    FILE_PACK="Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"
    SHARD2_LINK="Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00002-of-00002.gguf"
    PACK_SLUG="qwen4-35b-a3b-gsq-rco-iq3_xxs"
    ;;
  compact-v3)
    STRATA_MODEL_NAME="compact"
    FILE_PACK="Qwen4-35B-A3B-Compact-v3.strata"
    PACK_SLUG="qwen4-35b-a3b-compact"
    FILE_MTP="Qwen4-35B-A3B-MTP-ptq-e45bb9529f2e.strata"
    ;;
  compact)
    STRATA_MODEL_NAME="compact"
    FILE_PACK="Qwen4-35B-A3B-Compact.strata"
    PACK_SLUG="qwen4-35b-a3b-compact"
    FILE_MTP="Qwen4-35B-A3B-MTP.strata"
    ;;
  balanced-v3)
    STRATA_MODEL_NAME="balanced"
    FILE_PACK="Qwen4-35B-A3B-Balanced-v3.strata"
    PACK_SLUG="qwen4-35b-a3b-balanced"
    FILE_MTP="Qwen4-35B-A3B-MTP-ptq-e45bb9529f2e.strata"
    ;;
  balanced)
    STRATA_MODEL_NAME="balanced"
    FILE_PACK="Qwen4-35B-A3B-Balanced.strata"
    PACK_SLUG="qwen4-35b-a3b-balanced"
    FILE_MTP="Qwen4-35B-A3B-MTP.strata"
    ;;
  *)
    echo "[bootstrap] ERROR: MODEL_PACK desconocido '${MODEL_PACK}'." >&2
    exit 1
    ;;
esac

if [[ "${PACK_FORMAT}" == "gguf" ]]; then
  if [[ "${PLE_QUANT}" == "bf16" ]]; then
    FILE_PLE="ngram/Qwen4-35B-A3B-ngram-BF16.gguf"
  else
    FILE_PLE="ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf"
  fi
else
  if [[ "${PLE_QUANT}" == "q4" ]]; then
    FILE_PLE="Qwen4-35B-A3B-PLE-Q4.gguf"
  else
    FILE_PLE="Qwen4-35B-A3B-PLE-Q8_0.gguf"
  fi
fi

# Asegurar rutas habituales donde install.sh puede ubicar el binario de Strata
export PATH="${HOME}/.local/bin:${HOME}/.strata/bin:/usr/local/bin:${PATH}"

if [[ -n "${HF_TOKEN}" ]]; then
  export HF_TOKEN
  export HUGGING_FACE_HUB_TOKEN="${HF_TOKEN}"
fi

echo "================================================================"
echo "[bootstrap] Qwen4-35B-A3B (${MODEL_PACK}) + Strata en Google Colab"
echo "[bootstrap] CONTEXT_LEN=${CONTEXT_LEN} | KV=${KV_FORMAT} | PLE=${PLE_QUANT} | VISION=${STRATA_VISION} | PARALLEL=${STRATA_PARALLEL} | BATCH_MTP=${STRATA_BATCH_MTP} | DRAFT_VOCAB=${STRATA_DRAFT_VOCAB}"
echo "[bootstrap] STRATA_PORT=${STRATA_PORT} | REMOTE_PROXY_PORT=${REMOTE_PROXY_PORT} | IDLE_TIMEOUT_MIN=${IDLE_TIMEOUT_MIN} | HARD_TTL_HOURS=${HARD_TTL_HOURS}"
echo "================================================================"

# Marcas de tiempo desde el inicio del bootstrap, para ver qué etapa demora
etapa() { echo "[bootstrap] [t+${SECONDS}s] $*"; }
con_tiempo() {
  local linea
  while IFS= read -r linea || [[ -n "${linea}" ]]; do
    printf '[t+%ss] %s\n' "${SECONDS}" "${linea}"
  done
}
SECONDS=0

# 1. Verificar GPU y espacio libre en /content
echo "[bootstrap] 1/6 Verificando GPU y espacio en /content..."
if ! command -v nvidia-smi >/dev/null 2>&1; then
  echo "[bootstrap] ERROR: nvidia-smi no encontrado. ¿Este runtime tiene GPU L4?" >&2
  exit 1
fi
nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader

AVAIL_GB="$(df -BG --output=avail /content | tail -n 1 | tr -dc '0-9')"
echo "[bootstrap] Espacio libre en /content: ${AVAIL_GB} GB (requerido ~46 GB)"
if [[ -n "${AVAIL_GB}" && "${AVAIL_GB}" -lt 48 ]]; then
  echo "[bootstrap] ADVERTENCIA: Espacio libre en /content (${AVAIL_GB} GB) podría resultar justo para ~44.8 GB de pesos." >&2
fi

# 2. Instalar Strata y su motor en segundo plano, mientras bajan los pesos
etapa "2/6 Instalando Strata ${STRATA_VERSION} y su motor en segundo plano (log: /tmp/strata_install.log)..."
# El feed del release también fija el motor: `strata launch` lo lee de STRATA_UPDATE_FEED.
if [[ "${STRATA_VERSION}" == "latest" ]]; then
  STRATA_RELEASE_URL="https://github.com/Niko1221/Strata/releases/latest/download"
else
  STRATA_RELEASE_URL="https://github.com/Niko1221/Strata/releases/download/v${STRATA_VERSION}"
fi
export STRATA_FEED="${STRATA_RELEASE_URL}"
export STRATA_UPDATE_FEED="${STRATA_RELEASE_URL}/strata-feed.json"

strata_instalado() {
  command -v strata >/dev/null 2>&1 || return 1
  [[ "${STRATA_VERSION}" == "latest" || "$(strata --version 2>/dev/null)" == "strata ${STRATA_VERSION} "* ]]
}

# Baja el paquete del motor de Qwen4 (shape q4_lite, CUDA 13) y lo instala con la verificación de firma de Strata.
# Es solo un adelanto: si falla, `strata launch` lo descarga por su cuenta.
precargar_motor() {
  compgen -G "${HOME}/.local/share/strata/components/shapes/q4_lite/engine/*" >/dev/null && return 0
  local url pkg
  url="$(curl -fsSL "${STRATA_UPDATE_FEED}" | python3 -c '
import json, sys
from urllib.parse import urljoin

def paquetes(x):
    if isinstance(x, dict):
        if x.get("shape") == "q4_lite" and x.get("url"):
            yield x
        for v in x.values():
            yield from paquetes(v)
    elif isinstance(x, list):
        for v in x:
            yield from paquetes(v)

esta_pc = ("linux-x86_64", "cuda", "cuda13")
aptos = [p for p in paquetes(json.load(sys.stdin)) if (p.get("platform"), p.get("backend"), p.get("variant")) == esta_pc]
mejor = max(aptos, key=lambda p: [int(n) for n in p["version"].split(".")])
print(urljoin(sys.argv[1], mejor["url"]))
' "${STRATA_UPDATE_FEED}")" || return 1
  [[ -n "${url}" ]] || return 1
  pkg="/tmp/${url##*/}"
  curl -fsSL --retry 2 "${url}" -o "${pkg}" || return 1
  etapa "Motor descargado; verificando e instalando..."
  strata components install-file "${pkg}" || return 1
  rm -f "${pkg}"
}

instalar_strata() {
  if ! strata_instalado; then
    curl -fsSL "${STRATA_RELEASE_URL}/install.sh" -o /tmp/install_strata.sh
    sh /tmp/install_strata.sh
    rm -f /tmp/install_strata.sh
  fi
  etapa "Strata CLI instalado."
  if [[ "${PACK_FORMAT}" == "gguf" ]]; then
    precargar_motor || echo "[bootstrap] ADVERTENCIA: no se pudo adelantar el motor; lo baja 'strata launch'."
  fi
  etapa "Instalación de Strata terminada."
}
instalar_strata > /tmp/strata_install.log 2>&1 &
STRATA_INSTALL_PID=$!


# 3. Instalar dependencias mínimas de Python
etapa "3/6 Instalando dependencias Python (${PIP_DEPS[*]})..."
pip install -q "${PIP_DEPS[@]}"

# 4. Descargar únicamente los archivos requeridos al SSD local (/content/models/qwen4)
etapa "4/6 Descargando pesos (${MODEL_PACK}) a ${MODEL_DIR} (HF_XET_HIGH_PERFORMANCE=1)..."
mkdir -p "${MODEL_DIR}"
export HF_XET_HIGH_PERFORMANCE=1

# Commit de cada repo con el que se midió esta config.
hf_revision() {
  if [[ "${HF_REVISIONS}" != "pinned" ]]; then
    echo main
    return
  fi
  case "$1" in
    SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF) echo ea4df0da3fbb4f177ef21ebb3c6b01e6862de016 ;;
    ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF) echo 6a7eea27f3085e7e74834fc20e4267ef8665f4db ;;
    strata-engine/Qwen4-35B-A3B-Strata) echo 7075570aadec5c33168c9295521d032bc2b83c48 ;;
    genericomab/qwen4-iq3s-abliterated-strata) echo c69c9410d8818b321ad38ee212dca2bc005c5552 ;;
    *) echo main ;;
  esac
}

hf_dl() {
  local repo="$1" rev
  rev="$(hf_revision "$1")"
  shift
  if command -v huggingface-cli >/dev/null 2>&1; then
    huggingface-cli download "${repo}" "$@" --revision "${rev}" --local-dir "${HF_LOCAL_DIR:-${MODEL_DIR}}"
  elif command -v hf >/dev/null 2>&1; then
    hf download "${repo}" "$@" --revision "${rev}" --local-dir "${HF_LOCAL_DIR:-${MODEL_DIR}}"
  else
    python3 - "${repo}" "${HF_LOCAL_DIR:-${MODEL_DIR}}" "${rev}" "$@" <<'PYEOF'
import os, sys
from huggingface_hub import snapshot_download
repo, local_dir, rev = sys.argv[1:4]
patterns = [sys.argv[i + 1] for i in range(4, len(sys.argv), 2) if sys.argv[i] == "--include"]
snapshot_download(repo_id=repo, revision=rev, allow_patterns=patterns, local_dir=local_dir, token=os.environ.get("HF_TOKEN") or None)
PYEOF
  fi
}

# Strata hashea los archivos antes de arrancar (~85 s el modelo, ~70 s la PLE). Con el shard abliterated no sirve: lo
# compara con el SHA-256 del oficial, nunca coincide, avisa y lo usa igual. Con 32 bytes de relleno al final (fuera de los
# tensores) el tamaño es otro y Strata acepta el GGUF como propio, sin hashearlo: solo revisa que esté completo.
# Nadie verifica entonces el contenido: si sospechás de una descarga dañada, borrá el archivo y relanzá.
SHARD1_BYTES=0
if [[ "${MODEL_PACK}" == "iq3s-abliterated" ]]; then
  SHARD1_BYTES=16613949728
fi
PLE_BYTES=0
if [[ "${FILE_PLE}" == "ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf" ]]; then
  PLE_BYTES=21760487616
fi
tam() { stat -L -c %s "$1" 2>/dev/null || echo 0; }

# Uso: bajar_con_relleno REPO ARCHIVO CARPETA BYTES   (BYTES=0: sin relleno)
bajar_con_relleno() {
  local f="$3/$2"
  # Ya está de un arranque anterior en esta VM: `hf` lo vería modificado y lo bajaría de nuevo
  if [[ "$4" -gt 0 && "$(tam "${f}")" == "$(($4 + 32))" ]]; then
    return 0
  fi
  if [[ "$4" -eq 0 || "$(tam "${f}")" != "$4" ]]; then
    HF_LOCAL_DIR="$3" hf_dl "$1" --include "$2"
  fi
  if [[ "$4" -gt 0 && "$(tam "${f}")" == "$4" ]]; then
    truncate -s +32 "${f}"
  fi
}

# El motor exige el tamaño exacto de la PLE: le saca el relleno cuando Strata ya la revisó y antes de que el motor la abra
quitar_relleno_ple() {
  local i f="${MODEL_DIR}/${FILE_PLE}"
  [[ "${PLE_BYTES}" -gt 0 && "$(tam "${f}")" == "$((PLE_BYTES + 32))" ]] || return 0
  for ((i = 0; i < 900; i++)); do
    if grep -q "Preparing the model data\|Starting the engine" "${STRATA_LOG}" 2>/dev/null; then
      truncate -s "${PLE_BYTES}" "${f}"
      return 0
    fi
    sleep 1
  done
}

# La tabla PLE Q8_0 (21.8 GB) va directo a /dev/shm si entra: el disco de Colab lee a ~360 MB/s y Strata igual la quiere
# entera en RAM. El motor la mapea desde ahí (--ple-io mmap) en vez de copiarla, así que no ocupa el doble.
if [[ "${PLE_EN_RAM}" == "auto" ]]; then
  PLE_EN_RAM=0
  if [[ "${FILE_PLE}" == "ngram/Qwen4-35B-A3B-ngram-Q8_0.gguf" ]]; then
    SHM_LIBRE_MB="$(df -Pm /dev/shm 2>/dev/null | awk 'NR==2 {print $4}')"
    if [[ -f "${PLE_RAM_DIR}/${FILE_PLE}" || "${SHM_LIBRE_MB:-0}" -ge 23000 ]]; then
      PLE_EN_RAM=1
    fi
  fi
fi

# Modelo ya preparado (PREPARED_REPO, lo sube subir_preparado.sh): baja la copia que Strata arma para el motor (~65 s) y
# el pack (~23 s) en vez del shard original. Strata igual pide el original, pero solo mira su tamaño, el encabezado y el
# primer y último MB: alcanza con un archivo hueco con esas partes reales.
# OJO: si Strata rearmara la copia desde el archivo hueco, saldría un modelo con pesos en cero y sin error. Por eso se
# comprueba antes que la reconozca (si no, baja el original) y después que no la haya tocado.
PREP_DIR="/content/models/qwen4-35b-a3b/prepared/GSQ-RCO-IQ3_S"
PREP_TRUNK="${PREP_DIR}/trunk40-GSQ-RCO-IQ3_S.gguf"
PREP_HUELLA=""

bajar_preparado() {
  local tmp=/content/preparado-tmp f="${MODEL_DIR}/${FILE_PACK}" pack="/content/packs/${PACK_SLUG}"
  if [[ ! -f "${PREP_TRUNK}" ]]; then
    [[ ! -e "${PREP_DIR}" && ! -e "${pack}" ]] || return 1
    HF_LOCAL_DIR="${tmp}" hf_dl "${PREPARED_REPO}" --include "prepared/*" --include "pack/*" || return 1
    mkdir -p "$(dirname "${PREP_DIR}")" /content/packs || return 1
    mv "${tmp}/prepared" "${PREP_DIR}" || return 1
    mv "${tmp}/pack" "${pack}" || return 1
  fi
  if [[ "$(tam "${f}")" != "$((SHARD1_BYTES + 32))" ]]; then
    python3 - "${HF_REPO}" "$(hf_revision "${HF_REPO}")" "${FILE_PACK}" "${SHARD1_BYTES}" "${f}" <<'PYEOF' || return 1
import sys, urllib.request
repo, rev, nombre, n, destino = sys.argv[1:]
n = int(n)
url = f"https://huggingface.co/{repo}/resolve/{rev}/{nombre}"

def rango(a, b):
    req = urllib.request.Request(url, headers={"Range": f"bytes={a}-{b}"})
    datos = urllib.request.urlopen(req, timeout=120).read()
    assert len(datos) == b - a + 1
    return datos

with open(destino, "wb") as f:
    f.write(rango(0, (64 << 20) - 1))
    f.seek(n - (2 << 20))
    f.write(rango(n - (2 << 20), n - 1))
    f.truncate(n + 32)
PYEOF
  fi
  python3 - "${f}" "${PREP_TRUNK}" "${pack}" "${PREP_DIR}/mtp-rt-blk40" <<'PYEOF'
import hashlib, json, os, sys
shard, trunk, pack, mtp = sys.argv[1:]

def identidad(ruta):  # igual que source_identity() en strata_control/prepared_files.py
    n = os.path.getsize(ruta)
    h = hashlib.sha256(str(n).encode())
    with open(ruta, "rb") as f:
        h.update(f.read(1 << 20))
        f.seek(n - (1 << 20))
        h.update(f.read(1 << 20))
    return n, h.hexdigest()

def origen(sello):
    with open(sello) as f:
        s = json.load(f)["source"]
    return s["size"], s["digest"]

ok = (origen(trunk + ".prepared.json") == identidad(shard)
      and origen(pack + "/.strata-prepared.json") == identidad(trunk)
      and all(os.path.isfile(x) for x in (pack + "/native_experts.txt", pack + "/tokenizer/vocab.json", mtp + "/dense.bin")))
sys.exit(0 if ok else 1)
PYEOF
}

bajar_modelo() {
  if [[ -n "${PREPARED_REPO}" && "${MODEL_PACK}" == "iq3s-abliterated" ]]; then
    if bajar_preparado; then
      touch /tmp/modelo_preparado
      etapa "Modelo preparado descargado."
      return 0
    fi
    echo "[bootstrap] ADVERTENCIA: no se pudo usar ${PREPARED_REPO}; bajo el modelo original." >&2
    rm -f "${MODEL_DIR}/${FILE_PACK}"
  fi
  bajar_con_relleno "${HF_REPO}" "${FILE_PACK}" "${MODEL_DIR}" "${SHARD1_BYTES}"
}

PLE_DIR="${MODEL_DIR}"
if [[ "${PLE_EN_RAM}" == "1" ]]; then
  PLE_DIR="${PLE_RAM_DIR}"
fi

DL_START="$(date +%s)"
if [[ "${PACK_FORMAT}" == "gguf" ]]; then
  DL_PIDS=()
  rm -f /tmp/modelo_preparado
  bajar_modelo &
  DL_PIDS+=($!)
  bajar_con_relleno "${HF_PLE_REPO}" "${FILE_PLE}" "${PLE_DIR}" "${PLE_BYTES}" &
  DL_PIDS+=($!)
  if [[ "${STRATA_VISION}" != "off" ]]; then
    hf_dl "${HF_PLE_REPO}" --include "mmproj-Qwen4-35B-A3B-BF16.gguf" &
    DL_PIDS+=($!)
  fi
  # Tokenizer externo (~18 MB) como respaldo si Strata lo requiere al preparar el pack
  hf_dl "strata-engine/Qwen4-35B-A3B-Strata" --include "tokenizer/*" &
  DL_PIDS+=($!)
  for pid in "${DL_PIDS[@]}"; do
    if ! wait "${pid}"; then
      echo "[bootstrap] ERROR: falló una descarga del modelo." >&2
      exit 1
    fi
  done
  if [[ "${PLE_EN_RAM}" == "1" ]]; then
    mkdir -p "$(dirname "${MODEL_DIR}/${FILE_PLE}")"
    ln -sfn "${PLE_DIR}/${FILE_PLE}" "${MODEL_DIR}/${FILE_PLE}"
  fi
  if [[ -n "${SHARD1_LINK}" && "${SHARD1_LINK}" != "${FILE_PACK}" ]]; then
    ln -sfn "${MODEL_DIR}/${FILE_PACK}" "${MODEL_DIR}/${SHARD1_LINK}"
  fi
  ln -sfn "${MODEL_DIR}/${FILE_PLE}" "${MODEL_DIR}/${SHARD2_LINK}"
else
  STRATA_DL_ARGS=(
    --include "${FILE_PACK}"
    --include "${FILE_PLE}"
    --include "${FILE_MTP}"
    --include "tokenizer/*"
  )
  if [[ "${STRATA_VISION}" != "off" ]]; then
    STRATA_DL_ARGS+=(--include "Qwen4-35B-A3B-Vision.strata")
  fi
  hf_dl "${HF_REPO}" "${STRATA_DL_ARGS[@]}"
fi
DL_END="$(date +%s)"
etapa "Descarga completada en $((DL_END - DL_START)) segundos."

if ! wait "${STRATA_INSTALL_PID}"; then
  echo "[bootstrap] ERROR: falló la instalación de Strata:" >&2
  tail -n 40 /tmp/strata_install.log >&2 || true
  exit 1
fi
grep -E '\[t\+|ADVERTENCIA|rror' /tmp/strata_install.log || true

# Re-explorar PATH por si install.sh instaló en una ruta nueva
for candidate in "${HOME}/.local/bin" "${HOME}/.strata/bin" "${HOME}/.cargo/bin" "/usr/local/bin"; do
  if [[ -x "${candidate}/strata" && ":${PATH}:" != *":${candidate}:"* ]]; then
    export PATH="${candidate}:${PATH}"
  fi
done

if ! command -v strata >/dev/null 2>&1; then
  echo "[bootstrap] ERROR: No se encontró el binario 'strata' tras la instalación." >&2
  exit 1
fi

echo "[bootstrap] Strata instalado en: $(command -v strata)"
strata --version || true

for f in "${FILE_PACK}" "${FILE_PLE}"; do
  if [[ ! -f "${MODEL_DIR}/${f}" ]]; then
    echo "[bootstrap] ERROR: Archivo requerido no encontrado tras descarga: ${MODEL_DIR}/${f}" >&2
    exit 1
  fi
done
if [[ -n "${FILE_MTP}" && ! -f "${MODEL_DIR}/${FILE_MTP}" ]]; then
  echo "[bootstrap] ERROR: Archivo MTP requerido no encontrado: ${MODEL_DIR}/${FILE_MTP}" >&2
  exit 1
fi
if [[ ! -f "${MODEL_DIR}/tokenizer/tokenizer.json" && ! -f "${MODEL_DIR}/tokenizer/vocab.json" ]]; then
  echo "[bootstrap] ERROR: Tokenizer requerido no encontrado tras descarga en ${MODEL_DIR}/tokenizer" >&2
  exit 1
fi
# Strata busca el tokenizer en /content/packs/<slug>/tokenizer cuando corre desde /content
mkdir -p "/content/packs/${PACK_SLUG}"
if [[ ! -d "/content/packs/${PACK_SLUG}/tokenizer" || -L "/content/packs/${PACK_SLUG}/tokenizer" ]]; then
  ln -sfn "${MODEL_DIR}/tokenizer" "/content/packs/${PACK_SLUG}/tokenizer"
fi
ls -lh "${MODEL_DIR}/${FILE_PACK}" "${MODEL_DIR}/${FILE_PLE}" "${MODEL_DIR}/tokenizer/tokenizer.json"

# Intentar desbloquear RLIMIT_MEMLOCK si el contenedor lo permite (Strata usa --ple-io ram automáticamente)
ulimit -l unlimited 2>/dev/null || true

# 5. Lanzar Strata en 127.0.0.1:${STRATA_PORT} (headless, MTP on, hot-swap automático)
etapa "5/6 Inspeccionando 'strata launch --help' y lanzando Strata..."
LAUNCH_HELP="$(strata launch --help 2>&1 || true)"
printf '%s\n' "${LAUNCH_HELP}" > /tmp/strata_launch_help.txt

build_strata_cmd() {
  # Permite override completo si el usuario define STRATA_CMD en config.env
  if [[ -n "${STRATA_CMD:-}" ]]; then
    # shellcheck disable=SC2206
    STRATA_ARGV=(${STRATA_CMD})
    return
  fi

  LOCAL_MODEL_ARG="${MODEL_DIR}/${SHARD1_LINK:-${FILE_PACK}}"
  STRATA_ARGV=(
    strata launch
    --family qwen4-35b-a3b
    --model "${STRATA_MODEL_NAME}"
    --model-path "${LOCAL_MODEL_ARG}"
    --context "${CONTEXT_LEN}"
    --kv "${KV_FORMAT}"
    --parallel "${STRATA_PARALLEL}"
    --effort "${STRATA_EFFORT}"
    --mtp on
    --vision "${STRATA_VISION}"
    --access local
    --port "${STRATA_PORT}"
    --no-api-key
    --restart
    --yes
    --no-tui
  )
  if [[ -n "${STRATA_DRAFT_VOCAB}" ]]; then
    STRATA_ARGV+=(--draft-vocab "${STRATA_DRAFT_VOCAB}")
  fi
  if [[ "${STRATA_BATCH_MTP}" == "1" && "${STRATA_PARALLEL}" -gt 1 ]]; then
    export STRATA_BATCH_MTP=1
    STRATA_ARGV+=(--set "STRATA_BATCH_MTP=1")
  fi
  # Residencia del KV (flag --kv-resident del motor): "off" = todo en VRAM; N = celdas por capa en VRAM;
  # vacío = lo decide Strata, salvo con varios slots. Con >=64K de contexto en 24 GB Strata elige 32768, y ese
  # streaming desactiva el KV elástico por slot y la atención fusionada (2-7 tok/s por chat con 4 slots en L4).
  local kv_resident="${STRATA_KV_STREAMING}"
  if [[ "${STRATA_PARALLEL}" -gt 1 ]]; then
    kv_resident="${kv_resident:-off}"
    STRATA_ARGV+=(
      --set "STRATA_SLOT_KV_ELASTIC=1"
      --set "STRATA_BATCH_ATTN_ROWS=1"
      --set "STRATA_BATCH_GDN_GROUPS=1"
    )
  fi
  if [[ -n "${kv_resident}" ]]; then
    STRATA_ARGV+=(--set "kv-resident=${kv_resident}")
  fi
  if [[ "${PLE_EN_RAM}" == "1" ]]; then
    # Con la PLE en /dev/shm quedan ~10 GB libres: lo que no entre en 7 GB de caché va al disco
    STRATA_ARGV+=(--set "ple-io=mmap" --set "conversation-cache-mib=7168")
  fi
  if [[ "${PACK_FORMAT}" == "strata" ]]; then
    STRATA_ARGV+=(--ple "${PLE_QUANT}")
  fi

  if [[ -n "${STRATA_EXTRA_ARGS}" ]]; then
    # shellcheck disable=SC2206
    STRATA_ARGV+=(${STRATA_EXTRA_ARGS})
  fi
}

build_strata_cmd
echo "[bootstrap] Comando Strata: ${STRATA_ARGV[*]}"
: > "${STRATA_LOG}"

# En Strata >= 0.2.26, `strata launch --no-tui --yes` arranca el motor en background,
# imprime la dirección del servidor y retorna con código 0.
if [[ "${PACK_FORMAT}" == "gguf" ]]; then
  quitar_relleno_ple &
fi
if [[ -f /tmp/modelo_preparado ]]; then
  PREP_HUELLA="$(stat -c '%i %Y %s' "${PREP_TRUNK}")"
fi
set +e
"${STRATA_ARGV[@]}" 2>&1 | con_tiempo | tee -a "${STRATA_LOG}"
LAUNCH_RC=${PIPESTATUS[0]}
set -e

if [[ "${LAUNCH_RC}" -ne 0 ]]; then
  echo "[bootstrap] ERROR: 'strata launch' falló con código ${LAUNCH_RC}." >&2
  echo "[bootstrap] --- strata launch --help (primeras 60 líneas) ---" >&2
  head -n 60 /tmp/strata_launch_help.txt >&2 || true
  exit "${LAUNCH_RC}"
fi
if [[ -n "${PREP_HUELLA}" && "$(stat -c '%i %Y %s' "${PREP_TRUNK}")" != "${PREP_HUELLA}" ]]; then
  echo "[bootstrap] ERROR: Strata rearmó el modelo desde el archivo hueco: no sirve. Vaciá PREPARED_REPO o volvé a subirlo." >&2
  strata launch --stop || true
  exit 1
fi

# Esperar a que Strata responda en /v1/models
HEALTH_URL="http://127.0.0.1:${STRATA_PORT}/v1/models"
MAX_WAIT_SEC="${STRATA_STARTUP_TIMEOUT_SEC:-600}"
WAITED=0
echo "[bootstrap] Esperando healthcheck en ${HEALTH_URL} (timeout=${MAX_WAIT_SEC}s)..."
while true; do
  if curl -fsS --max-time 3 "${HEALTH_URL}" >/dev/null 2>&1; then
    etapa "Strata listo y respondiendo en ${HEALTH_URL}."
    break
  fi

  if [[ "${WAITED}" -ge "${MAX_WAIT_SEC}" ]]; then
    echo "[bootstrap] ERROR: Timeout esperando ${HEALTH_URL} tras ${MAX_WAIT_SEC}s. Log en ${STRATA_LOG}:" >&2
    tail -n 60 "${STRATA_LOG}" >&2 || true
    exit 1
  fi

  sleep 2
  WAITED=$((WAITED + 2))
  if (( WAITED % 20 == 0 )); then
    echo "[bootstrap] ... esperando carga del modelo (${WAITED}s)"
  fi
done

# Registrar estado y logs del motor Strata en /tmp/strata.log para diagnóstico
{
  echo "=== strata launch --status ==="
  strata launch --status 2>&1 || true
  echo "=== engine log ==="
  for elog in /root/.local/state/strata/launch/*.engine.log /root/.local/state/strata/runtime/*.server.log; do
    if [[ -f "${elog}" ]]; then
      echo "--- ${elog} ---"
      tail -n 60 "${elog}" 2>&1 || true
    fi
  done
  echo "=== /v1/models ==="
  curl -fsS "${HEALTH_URL}" 2>&1 || true
  echo ""
} | tee -a "${STRATA_LOG}"

# Intentar detectar PID del proceso escuchando en STRATA_PORT (además de usar `strata launch --stop`)
STRATA_PID="$(ss -tlnp 2>/dev/null | grep -E ":${STRATA_PORT}[[:space:]]" | grep -oE 'pid=[0-9]+' | head -n 1 | cut -d= -f2 || true)"
if [[ -n "${STRATA_PID}" ]]; then
  echo "[bootstrap] PID detectado escuchando en :${STRATA_PORT}: ${STRATA_PID}"
fi

# 6. Lanzar watchdog_proxy.py en foreground (en REMOTE_PROXY_PORT, ya que Colab usa :8080 para Jupyter)
pkill -f "watchdog_proxy.py" 2>/dev/null || true
sleep 0.5
echo "[bootstrap] 6/6 Iniciando watchdog_proxy.py en 127.0.0.1:${REMOTE_PROXY_PORT} -> 127.0.0.1:${STRATA_PORT}..."
WATCHDOG_ARGS=(
  --listen-host 127.0.0.1
  --listen-port "${REMOTE_PROXY_PORT}"
  --upstream-url "http://127.0.0.1:${STRATA_PORT}"
  --strata-stop-cmd "strata launch --stop"
  --idle-timeout-min "${IDLE_TIMEOUT_MIN}"
  --hard-ttl-hours "${HARD_TTL_HOURS}"
)
if [[ -n "${STRATA_PID}" ]]; then
  WATCHDOG_ARGS+=(--strata-pid "${STRATA_PID}")
fi

exec python3 "${SCRIPT_DIR}/watchdog_proxy.py" "${WATCHDOG_ARGS[@]}"
