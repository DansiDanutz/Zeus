#!/usr/bin/env bash
set -euo pipefail

VOICE_DIR="${ZEUS_VOICE_HOME:-$HOME/.local/share/zeus-voice}"
VENV_DIR="${VOICE_DIR}/.venv-parakeet"
REPO_ID="mlx-community/parakeet-tdt-0.6b-v2"

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Parakeet MLX requires Apple silicon (arm64)." >&2
  exit 1
fi

if command -v xs1000 >/dev/null 2>&1; then
  xs1000 status >/dev/null
fi

if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
  echo "Creating voice venv at ${VENV_DIR}..."
  mkdir -p "${VOICE_DIR}"
  python3 -m venv "${VENV_DIR}"
fi

echo "Installing parakeet-mlx into ${VENV_DIR}..."
if command -v xs1000 >/dev/null 2>&1; then
  xs1000 run "${VOICE_DIR}" -- "${VENV_DIR}/bin/pip" install --upgrade parakeet-mlx
  xs1000 run "${VOICE_DIR}" -- "${VENV_DIR}/bin/python" -c "from huggingface_hub import snapshot_download; print(snapshot_download('${REPO_ID}'))"
else
  "${VENV_DIR}/bin/pip" install --upgrade parakeet-mlx
  "${VENV_DIR}/bin/python" -c "from huggingface_hub import snapshot_download; print(snapshot_download('${REPO_ID}'))"
fi

cp "$(cd "$(dirname "$0")" && pwd)/zeus_parakeet_worker.py" "${VOICE_DIR}/zeus_parakeet_worker.py"
chmod +x "${VOICE_DIR}/zeus_parakeet_worker.py"
echo "Parakeet MLX 8-bit worker ready in ${VOICE_DIR}."
