#!/usr/bin/env bash
# setup.sh — Instalador local para colab-qwen4-strata (Linux / macOS)
# Crea el entorno virtual (.venv), instala google-colab-cli + aiohttp,
# configura `cpi`, integra el provider `colab-strata` en Pi y opcionalmente
# instala la skill y reglas globales para orquestadores (Antigravity, Claude Code, Codex, Pi).

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

YES=0
INSTALL_PI=1
INSTALL_SKILLS=1
INSTALL_AGENTS=1
SKIP_VENV=0

usage() {
  cat <<EOF
Uso: ./setup.sh [opciones]

Opciones:
  -y, --yes         Aceptar defaults sin preguntar
  --no-pi           No modificar ~/.pi/agent/models.json ni ~/.pi/agent/AGENTS.md
  --no-skills       No instalar la skill colab-qwen4-strata en ~/.agents/skills/
  --no-agents       No instalar/enlazar la regla global AGENTS.md/CLAUDE.md/GEMINI.md
  --skip-venv       No crear ni actualizar .venv
  -h, --help        Mostrar esta ayuda
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -y|--yes) YES=1; shift ;;
    --no-pi) INSTALL_PI=0; shift ;;
    --no-skills) INSTALL_SKILLS=0; shift ;;
    --no-agents) INSTALL_AGENTS=0; shift ;;
    --skip-venv) SKIP_VENV=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[setup] Opción desconocida: $1" >&2; usage; exit 1 ;;
  esac
done

ask_yes_no() {
  local prompt="$1"
  local default="${2:-S}"
  if [[ "${YES}" -eq 1 || ! -t 0 ]]; then
    [[ "${default}" == "S" ]]
    return
  fi
  local suffix="[S/n]"
  [[ "${default}" == "N" ]] && suffix="[s/N]"
  read -r -p "${prompt} ${suffix} " ans || ans="${default}"
  ans="${ans:-${default}}"
  [[ "${ans}" =~ ^[SsYy]$ ]]
}

echo "================================================================"
echo "  colab-qwen4-strata — Setup local"
echo "  Directorio: ${REPO_DIR}"
echo "================================================================"

# 1. Dependencias del sistema
for bin in python3 ssh curl; do
  if ! command -v "${bin}" >/dev/null 2>&1; then
    echo "[setup] ERROR: Falta '${bin}' en PATH." >&2
    exit 1
  fi
done

chmod +x "${REPO_DIR}/colab_bootstrap.sh" "${REPO_DIR}/launch_local.sh" "${REPO_DIR}/watchdog_proxy.py" "${REPO_DIR}/cpi" "${REPO_DIR}/strata_metrics_sync.py"

# 2. Entorno virtual Python (.venv)
if [[ "${SKIP_VENV}" -eq 0 ]]; then
  echo "[setup] 1/6 Configurando entorno virtual en ${REPO_DIR}/.venv..."
  if [[ ! -d "${REPO_DIR}/.venv" ]]; then
    python3 -m venv "${REPO_DIR}/.venv"
  fi
  "${REPO_DIR}/.venv/bin/pip" install -q --upgrade pip
  "${REPO_DIR}/.venv/bin/pip" install -q aiohttp==3.14.5 google-colab-cli==0.8.1 pysocks==1.7.1
  echo "[setup] google-colab-cli instalado: $("${REPO_DIR}/.venv/bin/colab" version 2>/dev/null || echo 'ok')"
fi

# 3. config.env
echo "[setup] 2/6 Verificando config.env..."
if [[ ! -f "${REPO_DIR}/config.env" ]]; then
  cp "${REPO_DIR}/config.env.example" "${REPO_DIR}/config.env"
  chmod 600 "${REPO_DIR}/config.env"
  echo "[setup] Creado ${REPO_DIR}/config.env desde config.env.example (gitignored)."
else
  echo "[setup] ${REPO_DIR}/config.env ya existe; se mantiene sin cambios."
fi

# 4. Clave SSH para `colab ssh --proxy-mode`
echo "[setup] 3/6 Verificando clave SSH (~/.ssh/id_ed25519.pub o id_ecdsa.pub)..."
if [[ -f "${HOME}/.ssh/id_ed25519.pub" || -f "${HOME}/.ssh/id_ecdsa.pub" ]]; then
  echo "[setup] Clave SSH detectada."
else
  if ask_yes_no "[setup] No se encontró clave SSH. ¿Generar ~/.ssh/id_ed25519 sin passphrase?" "S"; then
    mkdir -p "${HOME}/.ssh"
    chmod 700 "${HOME}/.ssh"
    ssh-keygen -t ed25519 -N "" -f "${HOME}/.ssh/id_ed25519"
  else
    echo "[setup] AVISO: 'colab ssh' requiere ~/.ssh/id_ed25519.pub o ~/.ssh/id_ecdsa.pub."
  fi
fi

# 5. Comando `cpi` en ~/.local/bin/cpi
echo "[setup] 4/6 Instalando comando 'cpi' en ~/.local/bin/cpi..."
mkdir -p "${HOME}/.local/bin"
ln -sfn "${REPO_DIR}/cpi" "${HOME}/.local/bin/cpi"
if [[ ":${PATH}:" != *":${HOME}/.local/bin:"* ]]; then
  echo "[setup] NOTA: Agregá ~/.local/bin a tu PATH (ej. export PATH=\"\$HOME/.local/bin:\$PATH\")."
fi

# 6. Integración con Pi (~/.pi/agent/models.json)
if [[ "${INSTALL_PI}" -eq 1 ]]; then
  if [[ -d "${HOME}/.pi/agent" ]] || command -v pi >/dev/null 2>&1; then
    if ask_yes_no "[setup] 5/6 ¿Registrar/actualizar el provider 'colab-strata' (256K + Visión + xhigh) en ~/.pi/agent/models.json?" "S"; then
      python3 - "${REPO_DIR}/examples/pi-models.json" <<'PYEOF'
import json, sys
from pathlib import Path

snippet = json.loads(Path(sys.argv[1]).read_text())
pi_models = Path.home() / ".pi" / "agent" / "models.json"
pi_models.parent.mkdir(parents=True, exist_ok=True)
if pi_models.exists():
    data = json.loads(pi_models.read_text())
else:
    data = {"providers": {}}
data.setdefault("providers", {})["colab-strata"] = snippet["providers"]["colab-strata"]
tmp = pi_models.with_suffix(".json.tmp")
tmp.write_text(json.dumps(data, indent=2) + "\n")
tmp.replace(pi_models)
print(f"[setup] Provider 'colab-strata' guardado en {pi_models}")
PYEOF
    fi
  else
    echo "[setup] 5/6 Pi no detectado (~/.pi/agent no existe); podés importar examples/pi-models.json más adelante."
  fi
fi

# 7. Skill compartida y regla global para orquestadores
if [[ "${INSTALL_SKILLS}" -eq 1 ]]; then
  if ask_yes_no "[setup] 6/6 ¿Instalar la skill 'colab-qwen4-strata' para orquestadores (~/.agents/skills + Claude/Codex/Pi)?" "S"; then
    python3 - "${REPO_DIR}" "${INSTALL_AGENTS}" "${INSTALL_PI}" <<'PYEOF'
import sys
from pathlib import Path

repo_dir = Path(sys.argv[1]).resolve()
install_agents = sys.argv[2] == "1"
install_pi = sys.argv[3] == "1"
home = Path.home()

# Renderizar SKILL.md con la ruta real de esta máquina
skill_dst_dir = home / ".agents" / "skills" / "colab-qwen4-strata"
skill_dst_dir.mkdir(parents=True, exist_ok=True)
skill_text = (repo_dir / "skills" / "colab-qwen4-strata" / "SKILL.md").read_text()
(skill_dst_dir / "SKILL.md").write_text(skill_text.replace("__REPO_DIR__", str(repo_dir)))
print(f"[setup] Skill instalada en {skill_dst_dir / 'SKILL.md'}")

# Enlazar skill en agentes presentes
for agent_root, skills_sub in [
    (home / ".claude", "skills"),
    (home / ".codex", "skills"),
    (home / ".pi" / "agent", "skills"),
]:
    if agent_root.exists():
        sp = agent_root / skills_sub
        sp.mkdir(parents=True, exist_ok=True)
        link = sp / "colab-qwen4-strata"
        if link.is_symlink():
            link.unlink()
        if not link.exists():
            link.symlink_to(skill_dst_dir)
            print(f"[setup] Symlink de skill creado: {link}")

if install_agents:
    agents_dst = home / ".agents" / "AGENTS.md"
    agents_text = (repo_dir / "agents" / "AGENTS.md").read_text().replace("__REPO_DIR__", str(repo_dir))
    if not agents_dst.exists():
        agents_dst.write_text(agents_text)
        print(f"[setup] Regla global creada en {agents_dst}")
    else:
        print(f"[setup] {agents_dst} ya existe; no se sobrescribió.")

    pointer_marker = "## Worker Qwen4-35B-A3B en Google Colab L4"
    pointer_block = (
        f"\n{pointer_marker}\n\n"
        "Esta máquina dispone del worker remoto `colab-strata/qwen4-35b-a3b-gsq-rco-iq3_s` "
        "(256K ctx, visión, MTP, caché de 4 conversaciones en `http://127.0.0.1:8080/v1`, comando `cpi`).\n"
        "Antes de encenderlo, paralelizar subagentes o apagarlo, activá la skill global `colab-qwen4-strata` "
        f"(`{skill_dst_dir / 'SKILL.md'}`). Priorizá tandas paralelas de 2–4 workers, usá `low`/`high` "
        f"(y `xhigh` solo on-demand) y apagá la VM con `{repo_dir}/.venv/bin/colab stop -s qwen4-strata-l4` "
        "al terminar un bloque largo.\n"
    )

    for agent_root, rule_rel in [
        (home / ".gemini" / "config", "GEMINI.md"),
        (home / ".claude", "CLAUDE.md"),
        (home / ".codex", "AGENTS.md"),
    ]:
        if agent_root.exists():
            link = agent_root / rule_rel
            if not link.exists() and not link.is_symlink():
                link.symlink_to(agents_dst)
                print(f"[setup] Regla global enlazada: {link} -> {agents_dst}")
            elif link.is_file() and not link.is_symlink():
                cur = link.read_text()
                if "colab-qwen4-strata" not in cur:
                    link.write_text((cur.rstrip() + "\n" + pointer_block).lstrip("\n"))
                    print(f"[setup] Referencia a skill global agregada a {link} (sin sobrescribir reglas previas)")

    if install_pi and (home / ".pi" / "agent").exists():
        pi_agents = home / ".pi" / "agent" / "AGENTS.md"
        marker = "## Worker Qwen4-35B-A3B en Google Colab L4"
        cur = pi_agents.read_text() if pi_agents.exists() else ""
        if marker not in cur:
            block = (
                f"\n{marker}\n\n"
                "Esta máquina tiene configurado el worker remoto `colab-strata/qwen4-35b-a3b-gsq-rco-iq3_s` "
                "(256K ctx, visión, MTP, caché de 4 conversaciones en `http://127.0.0.1:8080/v1`, comando `cpi`).\n"
                "Antes de encenderlo, paralelizar subagentes o apagarlo, cargá la skill `colab-qwen4-strata` "
                f"(`{skill_dst_dir / 'SKILL.md'}`). Priorizá tandas paralelas de 2–4 workers, usá `low`/`high` "
                f"(y `xhigh` solo on-demand) y apagá la VM con `{repo_dir}/.venv/bin/colab stop -s qwen4-strata-l4` "
                "al terminar un bloque largo.\n"
            )
            pi_agents.write_text((cur.rstrip() + "\n" + block).lstrip("\n"))
            print(f"[setup] Sección agregada a {pi_agents}")
PYEOF
  fi
fi

# 8. Tests locales del proxy watchdog
if [[ "${SKIP_VENV}" -eq 0 ]]; then
  echo "[setup] Corriendo tests locales del watchdog..."
  "${REPO_DIR}/.venv/bin/python" -m unittest discover -s "${REPO_DIR}" -p "test_*.py" -v
fi

echo ""
echo "================================================================"
echo "  ¡Setup completado!"
echo "================================================================"
echo "Próximos pasos (una sola vez):"
echo "  1. Autenticar Google Colab en tu navegador:"
echo "       ${REPO_DIR}/.venv/bin/colab usage"
echo "  2. Si es tu primera vez usando GPU paga en esa cuenta de Colab,"
echo "     abrí https://colab.research.google.com/#create=true, elegí GPU L4,"
echo "     hacé clic en Conectar una vez y luego Desconectar y eliminar entorno."
echo "  3. (Opcional) Editá ${REPO_DIR}/config.env para agregar tu HF_TOKEN."
echo ""
echo "Uso diario:"
echo "  - Con Pi (1 comando):        cpi"
echo "  - Solo servidor + túnel SSH: ./launch_local.sh"
echo "================================================================"
