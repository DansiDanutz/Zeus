#!/usr/bin/env bash
# Runs the whole test suite with coverage, a group of suites at a time. Swift Testing starts every test of
# a run at once; with about 1000 of them, a 3-core CI runner stalls each for 15 s and fails the tests that
# measure time.
set -uo pipefail
cd "$(dirname "$0")/.."

# Tests by suite or method prefix; whatever no group names runs last, so no test is ever left out.
# ToolOrchestratorTests deliberately blocks workers while measuring process deadlines.
# Mock Codex startup runs several subprocesses within the same 10-second turn budget.
groups=('[AB]' '[C-K]' '[L-Q]' 'S[a-k]' 'S[l-z]' 'ToolOrchestratorTests' 'ZeroGapV24Tests/warmCodex')
module='^ZeusCoreTests\.'
options=(--enable-swift-testing --disable-xctest --enable-code-coverage)

jobs="${ZEUS_BUILD_JOBS:-1}"
swift build --build-tests --enable-code-coverage -j "$jobs" -Xswiftc -disable-batch-mode || exit 1
# Browser tests also need the CLI on a clean runner with no prior debug build.
if [[ ! -x .build/debug/zeus ]]; then
    swift build --product zeus --enable-code-coverage -j "$jobs" -Xswiftc -disable-batch-mode || exit 1
fi
report="$(swift test --show-codecov-path)"
profiles="$(mktemp -d)"
trap 'rm -rf "$profiles"' EXIT
failed=0

run_group() {
    local name="$1"
    shift
    echo "::group::Tests $name"
    swift test --skip-build "${options[@]}" "$@" || { failed=1; echo "::error::Tests failed in group $name"; }
    echo "::endgroup::"
    mkdir "$profiles/$name" && cp "$(dirname "$report")"/*.profraw "$profiles/$name/" || failed=1
}

rest=()
for index in "${!groups[@]}"; do
    run_group "$index" --filter "$module${groups[$index]}"
    rest+=(--skip "$module${groups[$index]}")
done
run_group rest "${rest[@]}"

# Each run reports only its own coverage, so the groups are merged here.
binary="$(find "$(dirname "$report")/.." -path '*.xctest/Contents/MacOS/*' -type f -perm +111 | head -1)"
xcrun llvm-profdata merge -sparse "$profiles"/*/*.profraw -o "$profiles/all.profdata" \
    && xcrun llvm-cov export -instr-profile "$profiles/all.profdata" "$binary" > "$report" || failed=1
exit "$failed"
