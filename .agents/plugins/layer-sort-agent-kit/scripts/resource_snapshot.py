#!/usr/bin/env python3
"""Read-only, on-demand concurrency advice; not a scheduler or safety control."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
from typing import Any

MIB = 1024 * 1024
MAX_SENSOR_SCAN = 12


def read_text(path: Path) -> str | None:
    try:
        return path.read_text(encoding="utf-8").strip()
    except (OSError, UnicodeError):
        return None


def cpu_snapshot() -> dict[str, Any]:
    try:
        effective = len(os.sched_getaffinity(0))
        source = "process_affinity"
    except (AttributeError, OSError):
        effective = os.cpu_count()
        source = "host_cpu_count" if effective else "unavailable"
    try:
        load = os.getloadavg()[0]
    except (AttributeError, OSError):
        load = None
    return {"available_logical_cpus": effective, "cpu_count_source": source,
            "one_minute_load_average": load}


def cgroup_v2_memory() -> tuple[int | None, int | None, str]:
    """Use the tightest finite ancestor headroom only when cgroup v2 is visible."""
    root = Path("/sys/fs/cgroup")
    membership = read_text(Path("/proc/self/cgroup"))
    entries = [line[3:] for line in (membership or "").splitlines() if line.startswith("0::/")]
    if len(entries) != 1:
        return None, None, "unknown_not_resolved"
    relative = Path(entries[0].lstrip("/"))
    if ".." in relative.parts:
        return None, None, "unknown_not_resolved"
    current = root / relative
    limits: list[tuple[int, int]] = []
    while True:
        maximum = read_text(current / "memory.max")
        usage = read_text(current / "memory.current")
        if maximum is None or usage is None:
            return None, None, "unknown_not_resolved"
        if maximum != "max":
            try:
                cap, used = int(maximum), int(usage)
            except ValueError:
                return None, None, "unknown_not_resolved"
            if cap <= 0 or used < 0:
                return None, None, "unknown_not_resolved"
            limits.append((cap, max(0, cap - used)))
        if current == root:
            break
        current = current.parent
    if not limits:
        return None, None, "unlimited_visible"
    return min(cap for cap, _ in limits), min(headroom for _, headroom in limits), "finite_visible"


def memory_snapshot() -> dict[str, Any]:
    text = read_text(Path("/proc/meminfo"))
    values: dict[str, int] = {}
    for line in (text or "").splitlines():
        fields = line.split()
        if len(fields) >= 3 and fields[0] in ("MemTotal:", "MemAvailable:") and fields[2] == "kB":
            try:
                values[fields[0][:-1]] = int(fields[1]) * 1024
            except ValueError:
                pass
    # A process may belong to a nested cgroup or be under PRoot; host meminfo
    # alone does not establish usable memory for this process.
    limit, headroom, status = cgroup_v2_memory()
    return {"host_total_bytes": values.get("MemTotal"),
            "host_available_bytes": values.get("MemAvailable"),
            "process_memory_limit_bytes": limit,
            "cgroup_headroom_bytes": headroom,
            "process_limit_status": status}


def thermal_snapshot(root: Path = Path("/sys/class/thermal")) -> dict[str, Any]:
    try:
        zones = sorted(root.glob("thermal_zone*"), key=lambda p: p.name)[:MAX_SENSOR_SCAN]
    except OSError:
        zones = []
    samples: list[dict[str, Any]] = []
    for zone in zones:
        label = read_text(zone / "type")
        raw = read_text(zone / "temp")
        if not label or not raw or not label.lower().startswith(("cpu", "cpuss")):
            continue
        try:
            milli = int(raw)
        except ValueError:
            continue
        if -20000 <= milli <= 130000 and abs(milli) >= 1000:
            samples.append({"type": label, "celsius": milli / 1000})
    return {"cpu_sensor_samples_celsius": samples, "zones_scan_limit": MAX_SENSOR_SCAN,
            "status": "observed" if samples else "unknown"}


def battery_snapshot(root: Path = Path("/sys/class/power_supply")) -> dict[str, Any]:
    try:
        sources = sorted(root.iterdir())[:8]
    except OSError:
        sources = []
    for source in sources:
        if (read_text(source / "type") or "").lower() != "battery":
            continue
        percent = read_text(source / "capacity")
        status = read_text(source / "status")
        try:
            n = int(percent) if percent is not None else None
        except ValueError:
            n = None
        if n is not None and not 0 <= n <= 100:
            n = None
        return {"percent": n, "status": status or "unknown",
                "source": "sysfs" if n is not None else "unknown"}
    return {"percent": None, "status": "unknown", "source": "unknown"}


def recommend(snapshot: dict[str, Any], configured_max: int = 4) -> dict[str, Any]:
    if type(configured_max) is not int or not 1 <= configured_max <= 16:
        raise ValueError("max parallel must be an integer from 1 to 16")
    total = configured_max
    reasons: list[str] = []
    cpu = snapshot["cpu"]
    mem = snapshot["memory"]
    thermal = snapshot["thermal"]
    battery = snapshot["battery"]

    cores = cpu.get("available_logical_cpus")
    load = cpu.get("one_minute_load_average")
    if not isinstance(cores, int) or cores < 1:
        total = min(total, 1)
        reasons.append("CPU capacity unavailable")
    else:
        total = min(total, cores)
        if isinstance(load, (int, float)) and load >= 1.5 * cores:
            total = min(total, 1)
            reasons.append("one-minute system load is at least 1.5 per available CPU")
        elif isinstance(load, (int, float)) and load >= 0.9 * cores:
            total = min(total, 2)
            reasons.append("one-minute system load is at least 0.9 per available CPU")
        elif load is None:
            total = min(total, 2)
            reasons.append("system load unavailable")

    available = mem.get("host_available_bytes")
    host_total = mem.get("host_total_bytes")
    if not isinstance(available, int) or not isinstance(host_total, int) or host_total <= 0:
        total = min(total, 1)
        reasons.append("memory availability unavailable")
    elif available < 256 * MIB or available / host_total < 0.10:
        total = min(total, 1)
        reasons.append("low host available memory")
    elif available < 512 * MIB or available / host_total < 0.20:
        total = min(total, 2)
        reasons.append("reduced host available memory")
    status = mem.get("process_limit_status")
    headroom = mem.get("cgroup_headroom_bytes")
    if status == "finite_visible" and isinstance(headroom, int):
        if headroom < 256 * MIB:
            total = min(total, 1)
            reasons.append("low cgroup memory headroom")
        elif headroom < 512 * MIB:
            total = min(total, 2)
            reasons.append("reduced cgroup memory headroom")
    elif status != "unlimited_visible":
        # Host memory is not a process limit. Permit only one additional slot
        # when observable headroom and CPU load are ample; retain the unknown.
        ample = (status != "finite_visible" and isinstance(available, int) and isinstance(host_total, int)
                 and host_total > 0 and available >= 2048 * MIB
                 and available / host_total >= 0.25
                 and isinstance(cores, int) and cores >= 3
                 and isinstance(load, (int, float)) and load < 0.9 * cores)
        total = min(total, 3 if ample else 2)
        reasons.append("process memory limit unknown; bounded cap based on observable resources")

    temperatures = [x["celsius"] for x in thermal.get("cpu_sensor_samples_celsius", [])
                    if isinstance(x.get("celsius"), (int, float))]
    if temperatures and max(temperatures) >= 85:
        total = min(total, 1)
        reasons.append("observed CPU sensor at least 85 C")
    elif temperatures and max(temperatures) >= 75:
        total = min(total, 2)
        reasons.append("observed CPU sensor at least 75 C")

    percent = battery.get("percent")
    status = str(battery.get("status", "")).lower()
    if type(percent) is int and status == "discharging":
        if percent <= 15:
            total = min(total, 1)
            reasons.append("battery discharging at or below 15 percent")
        elif percent <= 30:
            total = min(total, 2)
            reasons.append("battery discharging at or below 30 percent")

    return {"parallel_tasks_including_main": total,
            "additional_parallel_tasks": max(0, total - 1),
            "reasons": reasons or ["no configured threshold reached"],
            "unknowns": [name for name, missing in (
                ("cpu_temperature", not temperatures),
                ("battery", type(percent) is not int or status not in ("charging", "discharging", "full", "not charging")),
                ("process_memory_limit", mem.get("process_limit_status") not in ("finite_visible", "unlimited_visible")),
                ("model_quota", True)) if missing]}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--max-parallel", type=int, default=4,
                        help="cap on total simultaneous tasks, including the main task (1–16)")
    args = parser.parse_args()
    if not 1 <= args.max_parallel <= 16:
        parser.error("--max-parallel must be from 1 to 16")
    snapshot = {"cpu": cpu_snapshot(), "memory": memory_snapshot(),
                "thermal": thermal_snapshot(), "battery": battery_snapshot(),
                "model_quota": {"status": "unknown"}}
    print(json.dumps({"schema_version": 1, "observation": snapshot,
                      "recommendation": recommend(snapshot, args.max_parallel),
                      "scope": "local advisory; no tasks or device settings changed"},
                     ensure_ascii=False, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
