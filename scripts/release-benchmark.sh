#!/bin/bash
# Runs the same tasks on this version of Zeus and on an earlier one, three times each, and compares them.
#   scripts/release-benchmark.sh <checkout of the earlier version> <folder for the results>
# The earlier checkout has to be a throwaway one: the benchmark and its helpers are copied into its tests.
# Nothing touches the person's screen, browsers, accounts or AI models. The planner is a script.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
earlier="$(cd "$1" && pwd)"
mkdir -p "$2"
results="$(cd "$2" && pwd)"
[ "$earlier" != "$here" ] || { echo "The earlier version needs a checkout of its own." >&2; exit 2; }

run() { # checkout, name, extra compiler flags
    (cd "$1" && swift build --build-tests ${3:-} >"$results/$2-build.log" 2>&1) || { echo "$2 does not build, see $results/$2-build.log" >&2; exit 1; }
    (cd "$1" && ZEUS_RELEASE_BENCHMARK="$results/$2.json" swift test --skip-build ${3:-} --filter ReleaseBenchmarkTests >"$results/$2-run.log" 2>&1) || { echo "$2 failed, see $results/$2-run.log" >&2; exit 1; }
}

python3 "$here/scripts/release_benchmark.py" prepare "$here" "$earlier"
run "$earlier" baseline "-Xswiftc -DZEUS_BASELINE"
run "$here" candidate
python3 "$here/scripts/release_benchmark.py" compare "$results/baseline.json" "$results/candidate.json" | tee "$results/summary.md"
