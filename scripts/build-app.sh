#!/usr/bin/env zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/Zeus.app"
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

# Derive monotonically increasing build numbers from the release version.
BUILD_NUMBER="$(python3 - "$VERSION_STR" <<'PYVER'
import sys
major, minor, patch = map(int, sys.argv[1].split("."))
if not (0 <= minor < 100 and 0 <= patch < 100):
    raise SystemExit("minor and patch versions must be between 0 and 99")
print(major * 10000 + minor * 100 + patch)
PYVER
)"
INSTALL_ROOT="${ZEUS_INSTALL_ROOT:-$HOME/Applications}"
if [[ "$INSTALL_ROOT" != "/" ]]; then
  INSTALL_ROOT="${INSTALL_ROOT%/}"
fi
INSTALL_APP="$INSTALL_ROOT/Zeus.app"
NO_INSTALL=0
NOTARIZE=0
ALLOW_ADHOC="${ZEUS_ALLOW_ADHOC:-0}"

for arg in "$@"; do
  case "$arg" in
    --no-install) NO_INSTALL=1 ;;
    --notarize) NOTARIZE=1 ;;
    --allow-adhoc) ALLOW_ADHOC=1 ;;
    *) echo "Unknown build option: $arg" >&2; exit 2 ;;
  esac
done

if [[ "$NOTARIZE" -eq 1 && "$ALLOW_ADHOC" -eq 1 ]]; then
  echo "Cannot combine --notarize with --allow-adhoc; Apple notarization requires a Developer ID Application certificate." >&2
  exit 1
fi

check_install_version() {
  [[ -e "$INSTALL_APP" || -L "$INSTALL_APP" ]] || return 0
  python3 - "$INSTALL_APP/Contents/Info.plist" "$VERSION_STR" <<'PYVERSION'
import plistlib
import re
import sys

def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+", value):
        raise ValueError(f"invalid version: {value!r}")
    return tuple(map(int, value.split(".")))

try:
    with open(sys.argv[1], "rb") as info:
        installed = plistlib.load(info)["CFBundleShortVersionString"]
    candidate = sys.argv[2]
    if version(candidate) < version(installed):
        sys.exit(f"Refusing Zeus downgrade from {installed} to {candidate}. Use make app for a build without installation.")
except (OSError, KeyError, TypeError, ValueError, plistlib.InvalidFileException) as error:
    sys.exit(f"Cannot verify Zeus version. Installation stopped: {error}")
PYVERSION
}

if [[ "$NO_INSTALL" -eq 0 ]]; then
  check_install_version
fi

cd "$ROOT_DIR"

if command -v danslab-workflow >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/danslab-workflow" ]]; then
  WORKFLOW_BIN="$(command -v danslab-workflow || echo "$HOME/.local/bin/danslab-workflow")"
  "$WORKFLOW_BIN" check --path "$ROOT_DIR" --command "swift build -c release"
fi

echo "==> Building release binaries (ZeusApp + zeus + ZeusHelper)..."
swift build -c release --product ZeusApp
swift build -c release --product zeus
swift build -c release --product ZeusHelper

BIN_DIR="$(swift build -c release --show-bin-path)"
GUI_BIN="$BIN_DIR/ZeusApp"
CLI_BIN="$BIN_DIR/zeus"
HELPER_BIN="$BIN_DIR/ZeusHelper"

if [[ ! -x "$GUI_BIN" || ! -x "$CLI_BIN" || ! -x "$HELPER_BIN" ]]; then
  echo "Missing built binaries in $BIN_DIR ($GUI_BIN, $CLI_BIN, $HELPER_BIN)" >&2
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
HELPER_APP="$APP_BUNDLE/Contents/SharedSupport/ZeusHelper.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Helpers" "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APP_BUNDLE/Contents/Library/LaunchAgents" "$HELPER_APP/Contents/MacOS"

# Keep GUI binary at Contents/MacOS/Zeus and CLI binary at Contents/Helpers/zeus
# to prevent case-insensitive APFS filename collisions.
cp "$GUI_BIN" "$APP_BUNDLE/Contents/MacOS/Zeus"
cp "$CLI_BIN" "$APP_BUNDLE/Contents/Helpers/zeus"
cp "$HELPER_BIN" "$HELPER_APP/Contents/MacOS/ZeusHelper"
cp "$ICNS_PATH" "$APP_BUNDLE/Contents/Resources/Zeus.icns"
cp "$ROOT_DIR/NOTICES.md" "$APP_BUNDLE/Contents/Resources/NOTICES.md"
rm -rf "$APP_BUNDLE/Contents/Resources/browser-extension"
cp -R "$ROOT_DIR/packaging/browser-extension" "$APP_BUNDLE/Contents/Resources/browser-extension"
cp "$ROOT_DIR/packaging/com.danslab.zeus.agent.plist" "$APP_BUNDLE/Contents/Library/LaunchAgents/com.danslab.zeus.agent.plist"
if [[ -d "$BIN_DIR/Zeus_ZeusUI.bundle" ]]; then
  cp -R "$BIN_DIR/Zeus_ZeusUI.bundle" "$APP_BUNDLE/Contents/Resources/Zeus_ZeusUI.bundle"
else
  echo "Missing Zeus_ZeusUI.bundle (Metal shader resources) in $BIN_DIR" >&2
  exit 1
fi
if [[ -f "$ROOT_DIR/scripts/zeus_tts_worker.py" ]]; then
  cp "$ROOT_DIR/scripts/zeus_tts_worker.py" "$APP_BUNDLE/Contents/Resources/zeus_tts_worker.py"
  chmod 755 "$APP_BUNDLE/Contents/Resources/zeus_tts_worker.py"
fi
if [[ -f "$ROOT_DIR/scripts/zeus_parakeet_worker.py" ]]; then
  cp "$ROOT_DIR/scripts/zeus_parakeet_worker.py" "$APP_BUNDLE/Contents/Resources/zeus_parakeet_worker.py"
  chmod 755 "$APP_BUNDLE/Contents/Resources/zeus_parakeet_worker.py"
fi
chmod 755 "$APP_BUNDLE/Contents/MacOS/Zeus" "$APP_BUNDLE/Contents/Helpers/zeus" "$HELPER_APP/Contents/MacOS/ZeusHelper"

cat > "$HELPER_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleExecutable</key>
	<string>ZeusHelper</string>
	<key>CFBundleIdentifier</key>
	<string>com.danslab.zeus.agent</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>Zeus Helper</string>
	<key>CFBundleDisplayName</key>
	<string>Zeus Helper</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>${VERSION_STR}</string>
	<key>CFBundleVersion</key>
	<string>${BUILD_NUMBER}</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
</dict>
</plist>
EOF

cat > "$APP_BUNDLE/Contents/Info.plist" <<EOF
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
	<string>${VERSION_STR}</string>
	<key>CFBundleVersion</key>
	<string>${BUILD_NUMBER}</string>
	<key>LSMinimumSystemVersion</key>
	<string>15.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSMicrophoneUsageDescription</key>
	<string>Zeus uses your microphone when you hold or press the voice shortcut to dictate desktop commands.</string>
	<key>NSCameraUsageDescription</key>
	<string>Zeus uses the camera only if you opt into local eye-tracking gaze hints. Frames stay in memory and are never saved or sent.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>Zeus uses on-device Apple Speech recognition to stream your spoken commands live while you talk.</string>
	<key>NSScreenCaptureUsageDescription</key>
	<string>Zeus captures your screen (excluding Zeus HUD and Privacy Blackout apps) so your selected vision model can inspect and guide or automate tasks.</string>
	<key>NSAppleEventsUsageDescription</key>
	<string>Zeus opens the apps your tasks need, and writes Mail drafts for you. It never sends one by itself.</string>
	<key>NSCalendarsFullAccessUsageDescription</key>
	<string>Zeus finds, adds and changes events when a task asks for it.</string>
	<key>NSRemindersFullAccessUsageDescription</key>
	<string>Zeus finds, adds and changes reminders when a task asks for it.</string>
	<key>NSContactsUsageDescription</key>
	<string>Zeus looks up the address or number of a person your task names.</string>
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
  if [[ "$ALLOW_ADHOC" -eq 1 ]]; then
    echo "WARNING: Ad-hoc signing enabled via --allow-adhoc (local development only; not for distribution)." >&2
    SIGN_IDENTITY="-"
  else
    echo "No Developer ID Application or Apple Development signing identity found. Refusing silent ad-hoc signing. Set ZEUS_SIGN_IDENTITY, install a signing certificate, or pass --allow-adhoc for local unsigned development." >&2
    exit 1
  fi
fi

if [[ "$SIGN_IDENTITY" == "-" ]]; then
  if [[ "$ALLOW_ADHOC" -ne 1 ]]; then
    echo "Ad-hoc signing (ZEUS_SIGN_IDENTITY=-) requires explicit --allow-adhoc or ZEUS_ALLOW_ADHOC=1." >&2
    exit 1
  fi
  if [[ "$NOTARIZE" -eq 1 ]]; then
    echo "Notarization cannot be combined with ad-hoc signing." >&2
    exit 1
  fi
fi

echo "==> Signing bundle with identity: $SIGN_IDENTITY"
ENTITLEMENTS="$ROOT_DIR/packaging/Zeus.entitlements"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP_BUNDLE/Contents/Helpers/zeus"
  codesign --force --sign - "$HELPER_APP"
  codesign --force --sign - --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE/Contents/Helpers/zeus"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$HELPER_APP"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --entitlements "$ENTITLEMENTS" "$APP_BUNDLE"
fi

codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

if [[ "$NOTARIZE" -eq 1 ]]; then
  if [[ "$SIGN_IDENTITY" != "Developer ID Application:"* ]]; then
    echo "Notarization requires a Developer ID Application signing identity (found: $SIGN_IDENTITY)" >&2
    exit 1
  fi

  NOTARY_ZIP="$BUILD_DIR/.Zeus-notarize-$$.zip"
  trap 'rm -f "$NOTARY_ZIP"' EXIT
  rm -f "$NOTARY_ZIP"
  echo "==> Archiving bundle for Apple notarization..."
  ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"

  SUBMIT_JSON=""
  if [[ -n "${ZEUS_NOTARY_PROFILE:-}" ]]; then
    echo "==> Submitting to Apple notary service via keychain profile..."
    SUBMIT_JSON="$(xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$ZEUS_NOTARY_PROFILE" --wait --output-format json)"
    SUBMISSION_ARGS=(--keychain-profile "$ZEUS_NOTARY_PROFILE")
  else
    NOTARY_ENV="${ZEUS_NOTARY_ENV:-}"
    if [[ ! -f "$NOTARY_ENV" ]]; then
      echo "Missing notarization env file at $NOTARY_ENV (set ZEUS_NOTARY_PROFILE or ZEUS_NOTARY_ENV)" >&2
      exit 1
    fi
    NOTARY_ENV_DIR="$(cd "$(dirname "$NOTARY_ENV")" && pwd)"
    # Load credentials in a subshell so unset local vars stay scoped cleanly
    NOTARY_EXPORTS="$(
      set -a
      source "$NOTARY_ENV"
      RAW_KEY="${NOTARY_KEY_PATH:-${key:-}}"
      RAW_KEY_ID="${NOTARY_KEY_ID:-${key_id:-}}"
      RAW_ISSUER="${NOTARY_ISSUER_ID:-${issuer:-}}"
      if [[ -z "$RAW_KEY" || -z "$RAW_KEY_ID" || -z "$RAW_ISSUER" ]]; then
        echo "Incomplete credentials in $NOTARY_ENV" >&2
        exit 1
      fi
      if [[ "$RAW_KEY" != /* ]]; then
        RAW_KEY="$NOTARY_ENV_DIR/$RAW_KEY"
      fi
      printf 'NOTARY_KEY_ABS=%q\nNOTARY_KEY_ID=%q\nNOTARY_ISSUER=%q\n' "$RAW_KEY" "$RAW_KEY_ID" "$RAW_ISSUER"
    )"
    eval "$NOTARY_EXPORTS"
    if [[ ! -f "$NOTARY_KEY_ABS" ]]; then
      echo "Notary API private key not found: $NOTARY_KEY_ABS" >&2
      exit 1
    fi
    echo "==> Submitting to Apple notary service..."
    SUBMIT_JSON="$(xcrun notarytool submit "$NOTARY_ZIP" --key "$NOTARY_KEY_ABS" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait --output-format json)"
    SUBMISSION_ARGS=(--key "$NOTARY_KEY_ABS" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
  fi

  rm -f "$NOTARY_ZIP"
  trap - EXIT

  NOTARY_PARSE="$(printf '%s' "$SUBMIT_JSON" | python3 -c '
import json, sys
d = json.load(sys.stdin)
print(d.get("status", ""))
print(d.get("id", ""))
')"
  NOTARY_STATUS="$(printf '%s\n' "$NOTARY_PARSE" | sed -n '1p')"
  NOTARY_ID="$(printf '%s\n' "$NOTARY_PARSE" | sed -n '2p')"
  echo "Notary submission ${NOTARY_ID}: ${NOTARY_STATUS}"
  if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    if [[ -n "$NOTARY_ID" ]]; then
      xcrun notarytool log "$NOTARY_ID" "${SUBMISSION_ARGS[@]}" >&2 || true
    fi
    exit 1
  fi

  echo "==> Stapling and verifying Gatekeeper status..."
  xcrun stapler staple "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
  codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
  spctl -a -vvv -t exec "$APP_BUNDLE"
fi

if [[ "$NO_INSTALL" -eq 0 && "$INSTALL_ROOT" == "$HOME/Applications" ]]; then
  mkdir -p "$INSTALL_ROOT"
fi

if [[ "$NO_INSTALL" -eq 0 && -d "$INSTALL_ROOT" && -w "$INSTALL_ROOT" ]]; then
  if command -v danslab-workflow >/dev/null 2>&1 || [[ -x "$HOME/.local/bin/danslab-workflow" ]]; then
    WORKFLOW_BIN="$(command -v danslab-workflow || echo "$HOME/.local/bin/danslab-workflow")"
    "$WORKFLOW_BIN" check --path "$INSTALL_ROOT" --command "ditto $APP_BUNDLE $INSTALL_APP"
  fi
  # Stage and rename on the same filesystem. A failed restore must leave
  # the previous bundle available for manual recovery.
  TRANSACTION="$(mktemp -d "$INSTALL_ROOT/.Zeus-install.XXXXXX")"
  STAGING_APP="$TRANSACTION/Zeus.app"
  BACKUP_APP="$TRANSACTION/previous.app"
  cleanup_staging() {
    rm -rf "$STAGING_APP"
    if [[ -e "$BACKUP_APP" || -L "$BACKUP_APP" ]]; then
      if [[ ! -e "$INSTALL_APP" && ! -L "$INSTALL_APP" ]]; then
        mv "$BACKUP_APP" "$INSTALL_APP" || echo "Previous app retained at $BACKUP_APP" >&2
      else
        echo "Previous app retained at $BACKUP_APP" >&2
      fi
    fi
    rmdir "$TRANSACTION" 2>/dev/null || true
  }
  trap cleanup_staging EXIT
  ditto "$APP_BUNDLE" "$STAGING_APP"
  codesign --verify --deep --strict --verbose=2 "$STAGING_APP"
  # Serialize the final check and swap across concurrent builds.
  zmodload zsh/system
  : >> "$INSTALL_ROOT/.zeus-install.lock"
  zsystem flock -t 30 -f install_lock "$INSTALL_ROOT/.zeus-install.lock"
  check_install_version
  if [[ -e "$INSTALL_APP" || -L "$INSTALL_APP" ]]; then
    mv "$INSTALL_APP" "$BACKUP_APP"
  fi
  mv "$STAGING_APP" "$INSTALL_APP"
  if ! codesign --verify --deep --strict --verbose=2 "$INSTALL_APP"; then
    mv "$INSTALL_APP" "$STAGING_APP"
    exit 1
  fi
  rm -rf "$BACKUP_APP"
  rmdir "$TRANSACTION"
  trap - EXIT
  touch "$INSTALL_APP"
  if [[ "$NOTARIZE" -eq 1 ]]; then
    xcrun stapler validate "$INSTALL_APP"
    spctl -a -vvv -t exec "$INSTALL_APP"
  fi
  if launchctl print "gui/$(id -u)/com.danslab.zeus.agent" >/dev/null 2>&1; then
    launchctl kickstart -k "gui/$(id -u)/com.danslab.zeus.agent" >/dev/null 2>&1 || true
  fi
  echo "Installed verified bundle at $INSTALL_APP"
else
  echo "Built verified bundle at $APP_BUNDLE"
fi
