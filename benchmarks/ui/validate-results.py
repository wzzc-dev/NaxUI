#!/usr/bin/env python3
"""Check a UI benchmark JSON file against its raw runner log."""

import argparse
import json
import math
from pathlib import Path
import re
import statistics


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("result", type=Path, help="runner JSON result")
parser.add_argument("log", type=Path, help="complete runner console log")
parser.add_argument("--samples-output", type=Path,
                    help="write normalized per-round samples as JSON")
args = parser.parse_args()

result = json.loads(args.result.read_text())
frameworks = tuple(result["frameworks"])
runs = result["runs"]
scenes = tuple(result["frameworks"][frameworks[0]]["scenes"])

pattern = re.compile(r"^run: round (\d+) (\w+) (\w+): map\[(.+)\]$")
rows = {}
for line in args.log.read_text().splitlines():
    match = pattern.match(line)
    if not match:
        continue
    round_number, framework, scene, encoded = match.groups()
    key = (int(round_number), framework, scene)
    if key in rows:
        raise SystemExit(f"duplicate sample row {key}")
    metrics = {}
    for token in encoded.split():
        name, value = token.split(":", 1)
        metrics[name] = float(value)
    rows[key] = metrics

expected = {
    (round_number, framework, scene)
    for round_number in range(1, runs + 1)
    for framework in frameworks
    for scene in scenes
}
if set(rows) != expected:
    missing = sorted(expected - set(rows))
    unexpected = sorted(set(rows) - expected)
    raise SystemExit(f"sample rows do not match result, missing={missing}, unexpected={unexpected}")

for framework in frameworks:
    for scene in scenes:
        recorded = result["frameworks"][framework]["scenes"][scene]
        sample_rows = [rows[(round_number, framework, scene)]
                       for round_number in range(1, runs + 1)]
        metrics = set(sample_rows[0])
        if any(set(sample) != metrics for sample in sample_rows):
            raise SystemExit(f"inconsistent metric fields for {framework}/{scene}")
        if set(recorded) != metrics:
            raise SystemExit(f"result metrics differ from raw samples for {framework}/{scene}")
        for metric in metrics:
            samples = [sample[metric] for sample in sample_rows]
            if not all(math.isfinite(value) and value >= 0 for value in samples):
                raise SystemExit(f"invalid {metric} samples for {framework}/{scene}")
            stats = recorded[metric]
            if stats != {
                "median": statistics.median(samples),
                "low": min(samples),
                "high": max(samples),
            }:
                raise SystemExit(f"incorrect summary for {framework}/{scene}/{metric}")

if args.samples_output:
    normalized = {
        "date": result["date"],
        "samples": [
            {"round": round_number, "framework": framework, "scene": scene, **metrics}
            for (round_number, framework, scene), metrics in sorted(rows.items())
        ],
    }
    args.samples_output.write_text(json.dumps(normalized, indent=2) + "\n")

print(f"Validated {len(rows)} sample rows against {args.result} and {args.log}.")
