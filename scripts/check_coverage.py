"""Check the line coverage in an llvm-cov export of the regression executable."""
import json
import os
from pathlib import Path
import sys


def check(report):
    data, = report["data"]
    manager, = (item for item in data["files"]
                if Path(item["filename"]).name == "VolumeManager.swift")
    metrics = [
        ("Regression executable", data["totals"]["lines"], 75),
        ("VolumeManager.swift", manager["summary"]["lines"], 90),
    ]
    rows = ["### Swift line coverage", "", "| Scope | Covered | Minimum |", "| --- | ---: | ---: |"]
    failures = []
    for name, lines, minimum in metrics:
        if lines["count"] <= 0:
            raise ValueError(f"No measurable lines for {name}")
        rate = 100 * lines["covered"] / lines["count"]
        rows.append(f"| {name} | {rate:.2f}% | {minimum}% |")
        if rate < minimum:
            failures.append(name)
    summary = "\n".join(rows)
    print(summary)
    if os.getenv("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as output:
            print(summary, file=output)
    if failures:
        raise ValueError("Coverage below minimum for " + ", ".join(failures))


if __name__ == "__main__":
    check(json.load(sys.stdin))
