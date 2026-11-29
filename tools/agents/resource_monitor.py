#!/usr/bin/env python3
"""Sample local resource advice during one agent session; never controls tasks."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import tempfile
import time

scheduler_path = Path(__file__).resolve().with_name('schedule_tasks.py')
spec = importlib.util.spec_from_file_location('schedule_tasks', scheduler_path)
scheduler = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scheduler)


def write_sample(output):
    advice = scheduler.local_advice()
    if advice is None:
        return False
    data = json.dumps({'version': 1, 'captured_at': time.time(), 'advice': advice})
    fd, temporary = tempfile.mkstemp(prefix='.resource-', dir=output.parent)
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, 'w', encoding='utf-8') as handle:
            handle.write(data)
        os.replace(temporary, output)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--interval', default=15, type=int, choices=range(1, 61))
    args = parser.parse_args()
    os.environ.pop('LS_RESOURCE_SNAPSHOT', None)
    while True:
        try:
            write_sample(args.output)
        except (OSError, ValueError):
            pass
        time.sleep(args.interval)

if __name__ == '__main__':
    main()
