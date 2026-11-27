#!/usr/bin/env python3
"""Summarize structured Antigravity step timings without exposing prompt content.

Mixed text/JSON streams are accepted. Durations are sums, not wall-clock time;
steps may overlap. This tool performs no model calls and controls no device.
"""
import argparse
import collections
import json
import math
import sys


def summarize(stream):
    groups = collections.defaultdict(lambda: {"count": 0, "seconds": 0.0, "max_seconds": 0.0, "errors": 0})
    parsed = 0
    for line in stream:
        try:
            event = json.loads(line)
        except (ValueError, TypeError):
            continue
        if not isinstance(event, dict):
            continue
        step = event.get("step_update")
        if not isinstance(step, dict) or step.get("state") not in ("DONE", "ERROR"):
            continue
        duration = step.get("duration_seconds")
        if isinstance(duration, bool) or not isinstance(duration, (int, float)) or not math.isfinite(duration) or duration < 0:
            continue
        kind = step.get("tool_name") or step.get("step_type") or "unknown"
        if not isinstance(kind, str):
            kind = "unknown"
        group = groups[kind]
        group["count"] += 1
        group["seconds"] += duration
        group["max_seconds"] = max(group["max_seconds"], duration)
        group["errors"] += int(step["state"] == "ERROR")
        parsed += 1
    return {"measured_steps": parsed, "duration_semantics": "sum of reported step durations; not wall time", "groups": dict(sorted(groups.items()))}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", help="Antigravity mixed JSONL log")
    args = parser.parse_args()
    try:
        with open(args.log, encoding="utf-8") as source:
            result = summarize(source)
    except OSError as exc:
        parser.exit(2, f"Cannot read log: {exc}\n")
    if not result["measured_steps"]:
        print("No measured step updates found", file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
