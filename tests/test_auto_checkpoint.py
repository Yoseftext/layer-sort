import fcntl
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
from unittest.mock import patch

SOURCE = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('task_checkpoint', SOURCE / 'tools/agents/task_checkpoint.py')
checkpoint = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checkpoint)


def inv(task):
    return {'active': [{'id': task, 'priority': 'P1', 'phone_mutation': False,
                        'writes': [], 'depends_on': [], 'minutes': 10}],
            'pending': [], 'completed': [], 'stop': False}


class AutomaticCheckpointTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                        'commit', '--allow-empty', '-qm', 'base'], check=True)
        target = self.root / 'tools/agents'
        target.mkdir(parents=True)
        for name in ('schedule_tasks.py', 'task_checkpoint.py'):
            shutil.copy(SOURCE / 'tools/agents' / name, target / name)
        self.scheduler = target / 'schedule_tasks.py'
        wrapper = self.root / 'tools/device-tests/agentctl'
        wrapper.parent.mkdir(parents=True)
        shutil.copy(SOURCE / 'tools/device-tests/agentctl', wrapper)
        self.wrapper = wrapper

    def run_scheduler(self, *tokens):
        return subprocess.run(['python3', str(self.scheduler), '--tokens', *tokens],
                              capture_output=True, text=True)

    def test_real_scheduler_saves_latest_but_invalid_input_cannot_overwrite(self):
        result = self.run_scheduler('active', 'first', 'P1', 'no', '10')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)['checkpoint']['status'], 'SAVED')
        self.assertEqual(checkpoint.inspect_automatic(self.root)['unresolved_active'], ['first'])
        bad = self.run_scheduler('active', 'second', 'WRONG', 'no', '10')
        self.assertNotEqual(bad.returncode, 0)
        self.assertEqual(checkpoint.inspect_automatic(self.root)['unresolved_active'], ['first'])
        result = self.run_scheduler('active', 'second', 'P1', 'no', '10')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(checkpoint.inspect_automatic(self.root)['unresolved_active'], ['second'])

    def test_agentctl_schedule_reaches_automatic_checkpoint(self):
        result = subprocess.run(['bash', str(self.wrapper), 'schedule', 'active', 'lead', 'P1', 'no', '10'],
                                capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(result.stdout)['checkpoint']['status'], 'SAVED')
        checked = subprocess.run(['bash', str(self.wrapper), 'checkpoint', 'automatic', 'status'],
                                 capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(checked.stdout)['unresolved_active'], ['lead'])

    def test_checkpoint_failure_does_not_change_scheduler_decision(self):
        (self.root / '.runtime').write_text('not a directory')
        result = self.run_scheduler('active', 'first', 'P1', 'no', '10')
        self.assertEqual(result.returncode, 0)
        data = json.loads(result.stdout)
        self.assertEqual(data['status'], 'ADVISORY')
        self.assertEqual(data['checkpoint']['status'], 'UNAVAILABLE')
        self.assertIn('admitted', data)

    def test_failed_atomic_replace_keeps_previous_checkpoint(self):
        checkpoint.save_latest(self.root, inv('first'))
        with patch.object(checkpoint.os, 'replace', side_effect=OSError('simulated crash')):
            with self.assertRaises(OSError):
                checkpoint.save_latest(self.root, inv('second'))
        self.assertEqual(checkpoint.inspect_automatic(self.root)['unresolved_active'], ['first'])

    def test_concurrent_lock_is_nonblocking_and_previous_checkpoint_survives(self):
        checkpoint.save_latest(self.root, inv('first'))
        lock = self.root / '.runtime/agent-evidence/checkpoints/.latest.lock'
        with open(lock, 'rb') as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            result = self.run_scheduler('active', 'second', 'P1', 'no', '10')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(json.loads(result.stdout)['checkpoint']['status'], 'UNAVAILABLE')
        self.assertEqual(checkpoint.inspect_automatic(self.root)['unresolved_active'], ['first'])

    def test_manual_latest_is_preserved_by_automatic_checkpoint(self):
        checkpoint.save(self.root, 'latest', inv('manual'))
        checkpoint.save_latest(self.root, inv('automatic'))
        self.assertEqual(checkpoint.inspect(self.root, 'latest')['unresolved_active'], ['manual'])
        self.assertEqual(checkpoint.inspect_automatic(self.root)['unresolved_active'], ['automatic'])


if __name__ == '__main__':
    unittest.main()
