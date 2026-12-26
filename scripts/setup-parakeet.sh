#!/usr/bin/env bash
set -euo pipefail

VOICE_DIR="${ZEUS_VOICE_HOME:-$HOME/.local/share/zeus-voice}"
VENV_DIR="${VOICE_DIR}/.venv-parakeet"
REPO_ID="mlx-community/parakeet-tdt-0.6b-v2"
PARAKEET_MLX_VERSION="${PARAKEET_MLX_VERSION:-}"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Parakeet MLX requires Apple silicon (arm64)." >&2
  exit 1
fi

if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
  echo "Creating voice venv at ${VENV_DIR}..."
  mkdir -p "${VOICE_DIR}"
  python3 -m venv "${VENV_DIR}"
fi

PKG_SPEC="parakeet-mlx"
if [[ -n "${PARAKEET_MLX_VERSION}" ]]; then
  PKG_SPEC="parakeet-mlx==${PARAKEET_MLX_VERSION}"
fi

echo "Installing ${PKG_SPEC} into ${VENV_DIR}..."
"${VENV_DIR}/bin/pip" install --upgrade "${PKG_SPEC}"
# Zeus reads this file, so that it uses exactly this copy and not an older one beside it.
SNAPSHOT="$("${VENV_DIR}/bin/python" -c "import os; from huggingface_hub import snapshot_download; print(snapshot_download('${REPO_ID}', revision=os.environ.get('PARAKEET_MODEL_REVISION') or None))" | tail -n 1)"
printf '%s\n' "${SNAPSHOT}" > "${VOICE_DIR}/parakeet-snapshot"

cp "$(cd "$(dirname "$0")" && pwd)/zeus_parakeet_worker.py" "${VOICE_DIR}/zeus_parakeet_worker.py"
chmod +x "${VOICE_DIR}/zeus_parakeet_worker.py"
echo "Parakeet MLX 8-bit worker ready in ${VOICE_DIR}."
