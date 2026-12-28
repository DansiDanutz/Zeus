#!/usr/bin/env bash
# Opt-in live acceptance suite for Zeus Executor (Waves 1–3).
# Never invoked automatically by CI or unit tests. Requires explicit --live.
set -euo pipefail

if [[ "${1:-}" != "--live" ]]; then
  cat <<'EOF'
Usage: ./scripts/live-executor-acceptance.sh --live [--provider <provider>] [--model <model>]

This script runs real end-to-end checks against your configured LLM provider,
Chrome extension, Mail.app, Keychain blind vault, and SQLite mission runner.
Pass --live explicitly when you want to spend API calls or hit live apps.
EOF
  exit 0
fi
shift

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ZEUS_BIN="$ROOT_DIR/.build/debug/zeus"
if [[ ! -x "$ZEUS_BIN" ]]; then
  echo "Building zeus CLI first..."
  swift build --package-path "$ROOT_DIR" --product zeus -j 1 -Xswiftc -disable-batch-mode
fi

echo "==> 1. Checking deterministic executor baseline"
"$ZEUS_BIN" eval --executor

echo "==> 2. Checking browser extension, mandates, tools, and vault status"
"$ZEUS_BIN" browser status || true
"$ZEUS_BIN" mandate list
"$ZEUS_BIN" tools list
"$ZEUS_BIN" vault list

echo "==> 3. Running live smoke prompt via zeus run --executor"
"$ZEUS_BIN" run "Run 'orchestrate shell echo live-executor-ok' and confirm the output." --executor --max-steps 5 "$@"

echo "Live executor acceptance completed."
