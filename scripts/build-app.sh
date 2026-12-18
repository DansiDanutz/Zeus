#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Zeus.app"
INSTALL_ROOT="/Volumes/XS1000/Applications"
INSTALL_APP="$INSTALL_ROOT/Zeus.app"
NO_INSTALL=0

for arg in "$@"; do
  case "$arg" in
    --no-install) NO_INSTALL=1 ;;
  esac
done

cd "$ROOT_DIR"

if command -v danslab-workflow >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/danslab-workflow" ]]; then
  WORKFLOW_BIN="$(command -v danslab-workflow || echo "$HOME/.local/bin/danslab-workflow")"
  "$WORKFLOW_BIN" check --path "$ROOT_DIR" --command "swift build -c release"
fi

echo "==> Building release binaries (ZeusApp + zeus)..."
swift build -c release --product ZeusApp
swift build -c release --product zeus

BIN_DIR="$(swift build -c release --show-bin-path)"
GUI_BIN="$BIN_DIR/ZeusApp"
CLI_BIN="$BIN_DIR/zeus"

if [[ ! -x "$GUI_BIN" || ! -x "$CLI_BIN" ]]; then
  echo "Missing built binaries in $BIN_DIR ($GUI_BIN, $CLI_BIN)" >&2
  exit 1
fi

ICNS_PATH="$ROOT_DIR/assets/Zeus.icns"
MASTER_ICON="$ROOT_DIR/assets/ZeusIcon-master.png"
ICON_SCRIPT="$ROOT_DIR/scripts/generate-icon.swift"
if [[ ! -f "$ICNS_PATH" || "$ICON_SCRIPT" -nt "$ICNS_PATH" || ( -f "$MASTER_ICON" && "$MASTER_ICON" -nt "$ICNS_PATH" ) ]]; then
  echo "==> Generating Zeus.icns..."
  if [[ -f "$MASTER_ICON" ]]; then
    swift "$ICON_SCRIPT" "$ICNS_PATH" "$MASTER_ICON"
  else
    swift "$ICON_SCRIPT" "$ICNS_PATH"
  fi
fi

echo "==> Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"

# Keep GUI binary at Contents/MacOS/Zeus and CLI binary at Contents/Helpers/zeus
# to prevent case-insensitive APFS filename collisions.
cp "$GUI_BIN" "$APP_BUNDLE/Contents/MacOS/Zeus"
cp "$CLI_BIN" "$APP_BUNDLE/Contents/Helpers/zeus"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/Zeus.icns"
if [[ -f "$ROOT_DIR/scripts/zeus_tts_worker.py" ]]; then
  cp "$ROOT_DIR/scripts/zeus_tts_worker.py" "$APP_BUNDLE/Contents/Resources/zeus_tts_worker.py"
  chmod 755 "$APP_BUNDLE/Contents/Resources/zeus_tts_worker.py"
fi
chmod 755 "$APP_BUNDLE/Contents/MacOS/Zeus" "$APP_BUNDLE/Contents/Helpers/zeus"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>Zeus</string>
	<key>CFBundleIconFile</key>
	<string>Zeus</string>
	<key>CFBundleIdentifier</key>
	<string>dev.danslab.zeus</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Zeus</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>2.0.0</string>
	<key>CFBundleVersion</key>
	<string>20</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>Zeus uses your microphone when you hold or press the voice shortcut to dictate desktop commands.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>Zeus uses on-device Apple Speech recognition to stream your spoken commands live while you talk.</string>
	<key>NSScreenCaptureUsageDescription</key>
	<string>Zeus captures your screen (excluding Zeus HUD and Privacy Blackout apps) so your selected vision model can inspect and guide or automate tasks.</string>
	<key>NSAppleEventsUsageDescription</key>
	<string>Zeus launches and focuses desktop applications requested by your tasks.</string>
</dict>
</plist>
EOF

SIGN_IDENTITY="${ZEUS_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1 || true)"
fi
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="-"
fi

echo "==> Signing bundle with identity: $SIGN_IDENTITY"
ENTITLEMENTS="$ROOT_DIR/packaging/Zeus.entitlements"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP_BUNDLE/Contents/Helpers/zeus"
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE/Contents/Helpers/zeus"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ "$NO_INSTALL" -eq 0 && -d "$INSTALL_ROOT" && -w "$INSTALL_ROOT" ]]; then
  if command -v danslab-workflow >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/danslab-workflow" ]]; then
    WORKFLOW_BIN="$(command -v danslab-workflow || echo "$HOME/.local/bin/danslab-workflow")"
    "$WORKFLOW_BIN" check --path "$INSTALL_ROOT" --command "ditto $APP_BUNDLE $INSTALL_APP"
  fi
  STAGING_APP="$INSTALL_ROOT/.Zeus.app.staging.$$"
  BACKUP_APP="$INSTALL_ROOT/.Zeus.app.backup.$$"
  cleanup_staging() {
    rm -rf "$STAGING_APP" "$BACKUP_APP"
  }
  trap cleanup_staging EXIT

  echo "==> Staging verified install at $STAGING_APP..."
  rm -rf "$STAGING_APP" "$BACKUP_APP"
  ditto "$APP_BUNDLE" "$STAGING_APP"
  codesign --verify --deep --strict --verbose=2 "$STAGING_APP"

  if [[ -e "$INSTALL_APP" ]]; then
    mv "$INSTALL_APP" "$BACKUP_APP"
  fi
  mv "$STAGING_APP" "$INSTALL_APP"
  rm -rf "$BACKUP_APP"
  trap - EXIT
  codesign --verify --deep --strict --verbose=2 "$INSTALL_APP"
  mkdir -p "$HOME/Applications"
  ln -sfn "$INSTALL_APP" "$HOME/Applications/Zeus.app"
  touch "$INSTALL_APP"
  echo "Installed verified bundle at $INSTALL_APP"
else
  echo "Built verified bundle at $APP_BUNDLE"
fi
