#!/usr/bin/env python3
"""Run local device regression checks once per device-code fingerprint.

This is a cooperative test gate, not OS isolation or proof of physical gameplay.
"""
from __future__ import annotations

import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import stat
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
STATE = ROOT / ".runtime" / "device-qa" / "local-check"
TEST_PATTERN = "test_device*.py"
REQUIRED_TESTS = ("test_device_qa_wrapper.py", "test_device_session_play.py",
                  "test_device_session_dispatch.py", "test_device_session_integration.py",
                  "test_device_local_check.py", "test_device_classic_batch.py")


def fingerprint(root: Path) -> str:
    paths = sorted((root / "tools" / "device-tests").glob("*.py"))
    paths += sorted((root / "tests").glob(TEST_PATTERN))
    paths += [root / "tools" / "device-tests" / "agentctl",
              root / "tools" / "device-tests" / "expected-debug-cert.sha256"]
    if not paths or any(not (root / "tests" / name).is_file() for name in REQUIRED_TESTS):
        raise RuntimeError("Device regression inputs are missing")
    digest = hashlib.sha256()
    for path in sorted(paths):
        if path.is_symlink() or not path.is_file():
            raise RuntimeError("Invalid device regression input")
        rel = path.relative_to(root).as_posix().encode()
        data = path.read_bytes()
        digest.update(len(rel).to_bytes(4, "big") + rel)
        digest.update(len(data).to_bytes(8, "big") + data)
    return digest.hexdigest()


def run_checks(root: Path) -> None:
    result = subprocess.run(
        [sys.executable, "-m", "unittest", "discover", "-s", "tests", "-p", TEST_PATTERN, "-q"],
        cwd=root, text=True, capture_output=True, timeout=90, check=False)
    if result.returncode != 0:
        raise RuntimeError("Device regression checks failed:\n" + result.stderr[-6000:])


def ensure(root: Path = ROOT, state: Path = STATE, check=run_checks, lock_timeout: float = 15.0) -> str:
    state.mkdir(mode=0o700, parents=True, exist_ok=True)
    state_info = state.lstat()
    if (not stat.S_ISDIR(state_info.st_mode) or state_info.st_uid != os.getuid()
            or stat.S_IMODE(state_info.st_mode) != 0o700):
        raise RuntimeError("Device check state directory is not private")
    lock_path = state / "lock"
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0), 0o600)
    with os.fdopen(fd, "a+") as lock:
        deadline = time.monotonic() + lock_timeout
        while True:
            try:
                fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise RuntimeError("Device check lock timed out")
                time.sleep(0.05)
        before = fingerprint(root)
        cache = state / "pass.json"
        try:
            cache_info = cache.lstat()
            if (not stat.S_ISREG(cache_info.st_mode) or cache_info.st_uid != os.getuid()
                    or stat.S_IMODE(cache_info.st_mode) != 0o600 or cache_info.st_nlink != 1):
                raise RuntimeError("Device check cache is not private")
            saved = json.loads(cache.read_text(encoding="utf-8"))
        except (FileNotFoundError, ValueError):
            saved = {}
        if saved == {"schema": 1, "fingerprint": before, "evidence": "local-mock-tests"}:
            return "CACHE_HIT"
        check(root)
        if fingerprint(root) != before:
            raise RuntimeError("Device inputs changed during local checks")
        fd, name = tempfile.mkstemp(prefix="device-check-", dir=state)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as out:
                json.dump({"schema": 1, "fingerprint": before, "evidence": "local-mock-tests"}, out)
                out.flush()
                os.fsync(out.fileno())
            os.replace(name, cache)
        finally:
            if os.path.exists(name):
                os.unlink(name)
        return "CHECK_PASS"


def main() -> int:
    try:
        result = ensure()
        print("DEVICE_LOCAL_" + result + " (local regression checks only; device operation follows separately)", file=sys.stderr)
        return 0
    except (OSError, RuntimeError, subprocess.TimeoutExpired) as error:
        print("DEVICE_LOCAL_UNKNOWN: " + str(error), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
