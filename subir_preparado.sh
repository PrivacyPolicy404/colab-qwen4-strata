#!/usr/bin/env bash
# Sube a Hugging Face el modelo que Strata ya preparó en esta VM, para usarlo con PREPARED_REPO.
# Correr DENTRO de la VM, con Strata ya arrancado una vez sin PREPARED_REPO y tras `hf auth login` (token de escritura).
# Uso: bash subir_preparado.sh USUARIO/REPO [--public]      (sin --public, el repo se crea privado)
set -euo pipefail
repo="${1:?Uso: subir_preparado.sh USUARIO/REPO [--public]}"
prep=/content/models/qwen4-35b-a3b/prepared/GSQ-RCO-IQ3_S
pack=/content/packs/qwen4-35b-a3b-gsq-rco-iq3_s
shard=/content/models/qwen4/Qwen4-35B-A3B-GSQ-RCO-IQ3_S-00001-of-00002.gguf
tmp=/content/subir

# Solo se sube lo preparado desde el original completo, nunca desde un shard hueco (PREPARED_REPO activo)
if [[ "$(du -Lm "${shard}" | cut -f1)" -lt 15000 ]]; then
  echo "ERROR: el shard de esta VM es hueco. Arrancá una vez con PREPARED_REPO vacío." >&2
  exit 1
fi
if [[ -e "${tmp}" ]]; then
  echo "ERROR: ya existe ${tmp}; borralo y repetí." >&2
  exit 1
fi
mkdir -p "${tmp}"
cp -al "${prep}" "${tmp}/prepared"  # enlaces duros: no duplica los 16 GB
cp -rL "${pack}" "${tmp}/pack"      # resuelve el symlink del tokenizer
cat > "${tmp}/README.md" <<'EOF'
---
license: apache-2.0
base_model: SC117/Qwen4-35B-A3B-abliterated-GSQ-RCO-GGUF
---
`Qwen4-35B-A3B-GSQ-RCO-IQ3_S-abliterated` (SC117, sobre la cuantización GSQ-RCO de ISTA-DASLab) ya preparado para el motor
de Strata 0.2.32: mismos pesos, reordenados. Lo usa https://github.com/PrivacyPolicy404/colab-qwen4-strata.
EOF
privado=(--private)
if [[ "${2:-}" == "--public" ]]; then
  privado=()
fi
hf upload "${repo}" "${tmp}" . "${privado[@]}"
echo "Listo. En config.env: PREPARED_REPO=${repo}"
