import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('scheduler', ROOT / 'tools/agents/schedule_tasks.py')
scheduler = importlib.util.module_from_spec(spec)
spec.loader.exec_module(scheduler)

class ResourceMonitorTests(unittest.TestCase):
    def test_cached_sample_is_used_and_stale_sample_is_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'sample.json'
            advice = {'recommendation': {'parallel_tasks_including_main': 2, 'unknowns': []}}
            path.write_text(json.dumps({'version': 1, 'captured_at': time.time(), 'advice': advice}))
            os.chmod(path, 0o600)
            self.assertEqual(scheduler.read_cached_advice(str(path)), advice)
            sample = {'version': 1, 'captured_at': time.time() - 100, 'advice': advice}
            path.write_text(json.dumps(sample))
            self.assertIsNone(scheduler.read_cached_advice(str(path)))

    def test_monitor_collects_and_terminates_without_device_or_model(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'sample.json'
            proc = subprocess.Popen(['/usr/bin/python3', '-I', str(ROOT / 'tools/agents/resource_monitor.py'),
                                     '--output', str(output), '--interval', '1'])
            try:
                deadline = time.monotonic() + 8
                while time.monotonic() < deadline and not output.exists():
                    if proc.poll() is not None:
                        self.fail('monitor exited before sampling')
                    time.sleep(0.05)
                self.assertTrue(output.exists())
                sample = json.loads(output.read_text())
                self.assertEqual(sample['version'], 1)
                self.assertIsInstance(sample['advice']['recommendation']['parallel_tasks_including_main'], int)
                self.assertEqual(output.stat().st_mode & 0o777, 0o600)
            finally:
                proc.terminate()
                proc.wait(timeout=5)

if __name__ == '__main__':
    unittest.main()
