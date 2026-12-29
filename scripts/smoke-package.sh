#!/usr/bin/env bash
# Run only non-mutating entry points in the assembled app.
set -euo pipefail
cd "$(dirname "$0")/.."
app="${1:-$PWD/build/Zeus.app}"
cli="$app/Contents/Helpers/zeus"
version="$(cat VERSION)"
codesign --verify --deep --strict "$app"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "$version"
expected="$(awk -F. '{ print $1*10000 + $2*100 + $3 }' VERSION)"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")" = "$expected"
codesign -d --entitlements - --xml "$app" 2>/dev/null | python3 -c 'import sys,plistlib; assert plistlib.loads(sys.stdin.buffer.read())["com.apple.security.device.camera"]'
"$app/Contents/MacOS/Zeus" --smoke-test | python3 -c 'import json,sys; j=json.load(sys.stdin); assert j["ok"] and j["version"]==sys.argv[1]' "$version"
for option in '--mode invalid' '--review dryRun' '--dryrun' '--review' '--mode act --mode guide'; do
  status=0
  "$cli" run "scroll down" --fake $option >/dev/null 2>&1 || status=$?
  test "$status" = 2 || { echo "Invalid option accepted: $option" >&2; exit 1; }
done
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | "$cli" mcp --interactive --dry-run | python3 -c 'import json,sys; assert any(t["name"]=="zeus_run_task" for t in json.load(sys.stdin)["result"]["tools"])'
# The command finds its app also when it is started through a link, and asks it about the helper. This only reads.
links="$(mktemp -d)"
trap 'rm -rf "$links"' EXIT
ln -s "$cli" "$links/zeus"
"$app/Contents/MacOS/Zeus" --helper-service state | python3 -c 'import json,sys; assert json.load(sys.stdin)["state"] in ("enabled","notRegistered","requiresApproval")'
if (PATH="$links:$PATH"; zeus helper status) | grep -q "no shortcut helper"; then echo "The linked command did not find its app" >&2; exit 1; fi
"$cli" demo --mode guide
"$cli" demo --mode act
"$cli" eval
echo "Packaged Zeus $version smoke passed"
