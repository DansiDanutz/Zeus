"""Measure SwiftPM's instrumented production sources. Never count test fixtures."""
import json
from pathlib import Path
import sys

report = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/codecov/Zeus.json")
files = json.loads(report.read_text())["data"][0]["files"]
root = Path(__file__).resolve().parents[1] / "Sources"
sources = {Path(f["filename"]).resolve(): f["summary"] for f in files}
failed = False
for path, floor, target in [(root, 68, 80), (root / "ZeusUI", 65, 70), (root / "ZeusCore", 80, 80)]:
    rows = [summary for file, summary in sources.items() if path in file.parents]
    if not rows:
        raise SystemExit(f"No coverage data for {path.name}")
    def percentage(metric):
        return 100 * sum(r[metric]["covered"] for r in rows) / sum(r[metric]["count"] for r in rows)
    lines = percentage("lines")
    print(f"{path.name} ({len(rows)} files)  {lines:.2f}% lines  {percentage('regions'):.2f}% regions  floor {floor}%  target {target}%")
    failed |= lines < floor
if failed:
    raise SystemExit("Coverage below regression floor")
