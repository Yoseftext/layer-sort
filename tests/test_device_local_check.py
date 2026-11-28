import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools/device-tests"))
import device_local_check as gate


class DeviceLocalCheckTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name) / "project"
        self.state = Path(self.tmp.name) / "state"
        (self.root / "tools/device-tests").mkdir(parents=True)
        (self.root / "tests").mkdir()
        for name in ("agentctl", "device_qa.py", "expected-debug-cert.sha256"):
            (self.root / "tools/device-tests" / name).write_text("v1")
        for name in gate.REQUIRED_TESTS:
            (self.root / "tests" / name).write_text("test-v1")

    def test_device_change_runs_only_local_gate_and_cache_is_reused(self):
        calls = []
        run = lambda root: calls.append(root)
        self.assertEqual(gate.ensure(self.root, self.state, run), "CHECK_PASS")
        self.assertEqual(gate.ensure(self.root, self.state, run), "CACHE_HIT")
        (self.root / "tools/device-tests/device_qa.py").write_text("v2")
        self.assertEqual(gate.ensure(self.root, self.state, run), "CHECK_PASS")
        self.assertEqual(len(calls), 2)

    def test_failed_check_does_not_create_pass(self):
        def fail(root):
            raise RuntimeError("failed")
        with self.assertRaises(RuntimeError):
            gate.ensure(self.root, self.state, fail)
        self.assertFalse((self.state / "pass.json").exists())

    def test_changing_device_code_during_check_cannot_pass(self):
        def change(root):
            (root / "tools/device-tests/device_qa.py").write_text("changed")
        with self.assertRaisesRegex(RuntimeError, "changed during"):
            gate.ensure(self.root, self.state, change)
        self.assertFalse((self.state / "pass.json").exists())

    def test_lock_contention_returns_unknown_without_indefinite_wait(self):
        from unittest.mock import patch
        with patch.object(gate.fcntl, "flock", side_effect=BlockingIOError):
            with self.assertRaisesRegex(RuntimeError, "lock timed out"):
                gate.ensure(self.root, self.state, lambda root: None, lock_timeout=0)

    def test_symlinked_cache_is_rejected(self):
        gate.ensure(self.root, self.state, lambda root: None)
        cache = self.state / "pass.json"
        cache.unlink()
        cache.symlink_to(self.root / "tests/test_device_qa_wrapper.py")
        with self.assertRaisesRegex(RuntimeError, "not private"):
            gate.ensure(self.root, self.state, lambda root: None)

    def test_cleanup_remains_available_when_local_gate_fails(self):
        import subprocess
        source = ROOT / "tools/device-tests/agentctl"
        target = self.root / "tools/device-tests/agentctl"
        target.write_text(source.read_text())
        (self.root / "tools/device-tests/session_play.py").write_text('print("RESTORE_PATH_CALLED")')
        (self.root / "tools/device-tests/device_local_check.py").write_text('raise SystemExit(19)')
        finished = subprocess.run(["bash", str(target), "game-finish"], capture_output=True, text=True)
        self.assertEqual(finished.returncode, 0)
        self.assertIn("RESTORE_PATH_CALLED", finished.stdout)
        blocked = subprocess.run(["bash", str(target), "game-open"], capture_output=True, text=True)
        self.assertEqual(blocked.returncode, 19)

    def test_missing_required_test_fails_closed(self):
        for name in gate.REQUIRED_TESTS:
            path = self.root / "tests" / name
            path.unlink()
            with self.subTest(name=name), self.assertRaisesRegex(RuntimeError, "missing"):
                gate.ensure(self.root, self.state, lambda root: None)
            path.write_text("test-v1")


if __name__ == "__main__":
    unittest.main()
