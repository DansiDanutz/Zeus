#!/usr/bin/env python3
"""Helpers of release-benchmark.sh: puts the benchmark into an earlier checkout, and compares two results."""
import json
import math
import re
import shutil
import statistics
import sys
from pathlib import Path

TESTS = Path("Tests/ZeusCoreTests")
# What ScriptedRun can only set in the newer version.
NEW_ONLY = [
    r" displayReader: \{ \[displayNow\] in displayNow\?\(\) \}, longestTask: longestTask,",
    r"            browserLink: browser \?\? NoBrowserLink\(\), nativeDesk: desk,(?= )",
    r"\n        \(config\.enableDexterLocator[^\n]*",
    r"\n    var browser: \(any BrowserLinking\)\?",
    r"\n    var desk = NativeDesk\(\[\]\)",
    r"\n    var longestTask = [^\n]*",
    r"; var outcome: TaskOutcome\?",
    r"\n                       outcome: await session\.lastOutcome,(?= events)",
    r"\n            case let \.outcome\(outcome\):[^\n]*",
]


def prepare(here: Path, earlier: Path) -> None:
    for name in ["ReleaseBenchmarkTests.swift", "FixtureWebsite.swift"]:
        shutil.copy(here / TESTS / name, earlier / TESTS / name)
    shutil.copytree(here / TESTS / "Fixtures/Documents", earlier / TESTS / "Fixtures/Documents", dirs_exist_ok=True)
    picture = (here / TESTS / "ScrollWatchTests.swift").read_text()
    picture = picture[: picture.index("@Suite(")].replace("import Testing\n", "")
    (earlier / TESTS / "TextPicture.swift").write_text(picture)
    script = (here / TESTS / "ScriptedRun.swift").read_text()
    for pattern in NEW_ONLY:
        script, count = re.subn(pattern, "", script)
        if count != 1:
            sys.exit(f"ScriptedRun.swift has changed: {pattern} was found {count} times")
    (earlier / TESTS / "ScriptedRun.swift").write_text(script)


def percentile(values: list, share: float) -> float:
    """The smallest value that at least this share of all values does not exceed."""
    return sorted(values)[max(0, math.ceil(len(values) * share) - 1)] if values else float("nan")


def summary(runs: list) -> dict:
    times = [run["seconds"] for run in runs]
    return {
        "right": f"{sum(run['isRight'] for run in runs)}/{len(runs)}",
        "no way to do it": sum(not run["isSupported"] for run in runs),
        "false successes": sum(run["isFalseSuccess"] and run["isSupported"] for run in runs),
        "unintended actions": sum(run["unintended"] for run in runs),
        "duplicate writes": sum(run["duplicates"] for run in runs),
        "pointer or keys in background tasks": sum(run["interference"] for run in runs),
        "held back before sending": sum(run["notSent"] for run in runs),
        "planner calls": sum(run["modelCalls"] for run in runs),
        "median s": f"{statistics.median(times):.2f}",
        "p95 s": f"{percentile(times, 0.95):.2f}",
    }


def compare(*files: str) -> None:
    results = [json.loads(Path(file).read_text()) for file in files]
    names = [Path(file).stem for file in files]
    for group in ["browser", "native", "visual", "all"]:
        columns = [summary([run for run in result if group in (run["group"], "all")]) for result in results]
        print(f"\n### {group}\n\n| | {' | '.join(names)} |\n|---|{'---|' * len(names)}")
        for key in columns[0]:
            print(f"| {key} | {' | '.join(str(column[key]) for column in columns)} |")
    print(f"\n### Right in how many of 3 tries\n\n| Task | {' | '.join(names)} |\n|---|{'---|' * len(names)}")
    for name in dict.fromkeys(run["name"] for run in results[-1]):
        shares = [str(sum(run["isRight"] for run in result if run["name"] == name)) + ("" if all(run["isSupported"] for run in result if run["name"] == name) else " (no way)") for result in results]
        print(f"| {name} | {' | '.join(shares)} |")


if __name__ == "__main__":
    command, *arguments = sys.argv[1:]
    if command == "prepare":
        prepare(*map(Path, arguments))
    else:
        compare(*arguments)
