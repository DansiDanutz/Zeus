#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_FILE="$ROOT_DIR/VERSION"
if [[ ! -f "$VERSION_FILE" ]]; then
  echo "Missing VERSION file at $VERSION_FILE" >&2
  exit 1
fi
VERSION_STR="$(tr -d '[:space:]' < "$VERSION_FILE")"
if [[ -z "$VERSION_STR" ]]; then
  echo "Empty VERSION file at $VERSION_FILE" >&2
  exit 1
fi

APP_PATH=""
ALLOW_UNSIGNED=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --app)
      APP_PATH="${2:-}"
      shift 2
      ;;
    --unsigned)
      ALLOW_UNSIGNED=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      echo "Usage: $0 [--app <path/to/Zeus.app>] [--unsigned]" >&2
      exit 1
      ;;
  esac
done

resolve_app_bundle() {
  if [[ -n "$APP_PATH" ]]; then
    printf '%s' "$APP_PATH"
    return
  fi
  if [[ -d /Volumes ]]; then
    for candidate in /Volumes/*/Applications/Zeus.app(N); do
      [[ "$candidate" == "/Volumes/Macintosh HD/Applications/Zeus.app" ]] && continue
      [[ -L "$(dirname "$candidate")" ]] && continue
      if [[ -d "$candidate" && -f "$candidate/Contents/Info.plist" ]]; then
        local ver
        ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$candidate/Contents/Info.plist" 2>/dev/null || true)"
        if [[ "$ver" == "$VERSION_STR" ]]; then
          printf '%s' "$candidate"
          return
        fi
      fi
    done
  fi
  if [[ -d "$ROOT_DIR/build/Zeus.app" ]]; then
    printf '%s' "$ROOT_DIR/build/Zeus.app"
    return
  fi
  echo "Could not locate Zeus.app for version $VERSION_STR. Pass --app <path> or run ./scripts/build-app.sh first." >&2
  exit 1
}

SOURCE_APP="$(resolve_app_bundle)"
if [[ ! -d "$SOURCE_APP" || ! -f "$SOURCE_APP/Contents/Info.plist" ]]; then
  echo "Invalid app bundle: $SOURCE_APP" >&2
  exit 1
fi

BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$SOURCE_APP/Contents/Info.plist")"
if [[ "$BUNDLE_VERSION" != "$VERSION_STR" ]]; then
  echo "Version mismatch: bundle has '$BUNDLE_VERSION', VERSION file has '$VERSION_STR' ($SOURCE_APP)" >&2
  exit 1
fi

if [[ "$ALLOW_UNSIGNED" -ne 1 ]]; then
  echo "==> Verifying signature and Gatekeeper status on $SOURCE_APP..."
  codesign --verify --deep --strict "$SOURCE_APP"
  spctl -a -vvv -t exec "$SOURCE_APP"
fi

OUT_DIR="$ROOT_DIR/build"
mkdir -p "$OUT_DIR"
ZIP_NAME="Zeus-${VERSION_STR}-macos-arm64.zip"
ZIP_PATH="$OUT_DIR/$ZIP_NAME"
SHA_PATH="$ZIP_PATH.sha256"

if command -v danslab-workflow >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/danslab-workflow" ]]; then
  WORKFLOW_BIN="$(command -v danslab-workflow || echo "$HOME/.local/bin/danslab-workflow")"
  "$WORKFLOW_BIN" check --path "$OUT_DIR" --command "ditto -c -k --keepParent $SOURCE_APP $ZIP_PATH"
fi

echo "==> Packaging $SOURCE_APP -> $ZIP_PATH..."
rm -f "$ZIP_PATH" "$SHA_PATH"
ditto -c -k --keepParent "$SOURCE_APP" "$ZIP_PATH"

SHA256="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
printf '%s  %s\n' "$SHA256" "$ZIP_NAME" > "$SHA_PATH"

echo "Archive:  $ZIP_PATH"
echo "Checksum: $SHA_PATH"
echo "SHA-256:  $SHA256"
