#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/VERSION"
MODELS_FILE="$ROOT_DIR/Sources/ZeusCore/Models.swift"
BUILD_SCRIPT="$ROOT_DIR/scripts/build-app.sh"

if [[ ! -f "$VERSION_FILE" ]]; then
  echo "Missing VERSION file at $VERSION_FILE" >&2
  exit 1
fi

EXPECTED_VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
if [[ -z "$EXPECTED_VERSION" ]]; then
  echo "VERSION file is empty" >&2
  exit 1
fi

MODELS_VERSION="$(sed -n 's/^public let zeusVersion = "\([^"]*\)".*/\1/p' "$MODELS_FILE" | head -n 1)"
if [[ "$MODELS_VERSION" != "$EXPECTED_VERSION" ]]; then
  echo "Version mismatch: VERSION='$EXPECTED_VERSION' vs Sources/ZeusCore/Models.swift='$MODELS_VERSION'" >&2
  exit 1
fi

if ! grep -q 'VERSION_STR' "$BUILD_SCRIPT" || ! grep -q '<string>\${VERSION_STR}</string>' "$BUILD_SCRIPT"; then
  echo "scripts/build-app.sh must read CFBundleShortVersionString from VERSION" >&2
  exit 1
fi

echo "OK: version $EXPECTED_VERSION synchronized across VERSION, Sources/ZeusCore/Models.swift, and scripts/build-app.sh"
