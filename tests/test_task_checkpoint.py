import copy
import json
import os
import shutil
import subprocess
import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

MODULE = Path(__file__).resolve().parents[1] / 'tools/agents/task_checkpoint.py'
spec = importlib.util.spec_from_file_location('task_checkpoint', MODULE)
checkpoint = importlib.util.module_from_spec(spec)
spec.loader.exec_module(checkpoint)


def inventory():
    task = {'id': 'WORK-1', 'priority': 'P2', 'phone_mutation': True,
            'writes': ['tree:src/file'], 'depends_on': [], 'minutes': 10}
    pending = {'id': 'WORK-2', 'priority': 'P3', 'phone_mutation': False,
               'writes': [], 'depends_on': ['WORK-1'], 'minutes': 5}
    return {'active': [task], 'pending': [pending], 'completed': ['OLD-1'], 'stop': False}


class CheckpointTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.head = patch.object(checkpoint, 'git_head', return_value='a' * 40)
        self.head.start()
        self.addCleanup(self.head.stop)

    def test_interrupted_work_needs_reconciliation_and_is_not_replayed(self):
        checkpoint.save(self.root, 'session1', inventory())
        plan = checkpoint.inspect(self.root, 'session1')
        self.assertEqual(plan['status'], 'RECONCILIATION_REQUIRED')
        self.assertEqual(plan['unresolved_active'], ['WORK-1'])
        self.assertEqual(plan['pending_state_uncertain'], ['WORK-2'])
        self.assertEqual(plan['inventory'], inventory())
        self.assertEqual(plan['execution'], 'NONE')
        self.assertEqual(plan['verification'], 'UNVERIFIED_CLAIMS')
        self.assertTrue(plan['head_matches'])

    def test_changed_head_never_authorizes_resume(self):
        checkpoint.save(self.root, 'session1', inventory())
        with patch.object(checkpoint, 'git_head', return_value='b' * 40):
            plan = checkpoint.inspect(self.root, 'session1')
        self.assertFalse(plan['head_matches'])
        self.assertEqual(plan['status'], 'RECONCILIATION_REQUIRED')

    def test_new_checkpoint_is_immutable_and_invalid_inventory_is_rejected(self):
        checkpoint.save(self.root, 'session1', inventory())
        with self.assertRaises(FileExistsError):
            checkpoint.save(self.root, 'session1', inventory())
        invalid = copy.deepcopy(inventory())
        invalid['active'][0]['id'] = '../escape'
        with self.assertRaises(ValueError):
            checkpoint.save(self.root, 'session2', invalid)
        with self.assertRaises(ValueError):
            checkpoint.inspect(self.root, '../escape')

    def test_group_writable_existing_checkpoint_directory_is_rejected(self):
        folder = self.root / '.runtime/agent-evidence/checkpoints'
        folder.mkdir(parents=True, mode=0o700)
        os.chmod(folder, 0o777)
        with self.assertRaises(ValueError):
            checkpoint.save(self.root, 'unsafe', inventory())

    def test_tampered_or_symlink_checkpoint_is_rejected(self):
        checkpoint.save(self.root, 'session1', inventory())
        target = self.root / '.runtime/agent-evidence/checkpoints/session1.json'
        target.write_text('{"version":1}')
        with self.assertRaises(ValueError):
            checkpoint.inspect(self.root, 'session1')
        (target.parent / 'session2.json').symlink_to(target)
        with self.assertRaises(OSError):
            checkpoint.inspect(self.root, 'session2')

    def test_worktree_state_detects_tracked_and_untracked_changes_without_paths(self):
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        tracked = self.root / 'tracked.txt'
        tracked.write_text('original')
        subprocess.run(['git', '-C', str(self.root), 'add', 'tracked.txt'], check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                        'commit', '-q', '-m', 'base'], check=True)
        self.assertEqual(checkpoint.worktree_state(self.root), 'CLEAN')
        tracked.write_text('changed')
        self.assertEqual(checkpoint.worktree_state(self.root), 'DIRTY')
        subprocess.run(['git', '-C', str(self.root), 'checkout', '--', 'tracked.txt'], check=True)
        (self.root / 'untracked.txt').write_text('new')
        self.assertEqual(checkpoint.worktree_state(self.root), 'DIRTY')

    def test_unknown_worktree_state_requires_reconciliation(self):
        inv = {'active': [], 'pending': [], 'completed': [], 'stop': False}
        checkpoint.save(self.root, 'session1', inv)
        with patch.object(checkpoint, 'worktree_state', return_value='UNKNOWN'):
            result = checkpoint.inspect(self.root, 'session1')
        self.assertEqual(result['worktree_state'], 'UNKNOWN')
        self.assertEqual(result['status'], 'RECONCILIATION_REQUIRED')
        self.assertEqual(result['execution'], 'NONE')
        with patch.object(checkpoint, 'worktree_state', return_value='DIRTY'):
            self.assertEqual(checkpoint.inspect(self.root, 'session1')['status'], 'RECONCILIATION_REQUIRED')
        with patch.object(checkpoint, 'worktree_state', return_value='CLEAN'):
            self.assertEqual(checkpoint.inspect(self.root, 'session1')['status'], 'MANUAL_REVIEW')

    def test_agentctl_wrapper_saves_and_inspects_without_replay(self):
        source = Path(__file__).resolve().parents[1]
        for name in ('tools/device-tests/agentctl', 'tools/agents/task_checkpoint.py', 'tools/agents/schedule_tasks.py'):
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, target)
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                        'commit', '-q', '--allow-empty', '-m', 'base'], check=True)
        wrapper = str(self.root / 'tools/device-tests/agentctl')
        saved = subprocess.run(['bash', wrapper, 'checkpoint', 'save', 'CHECK-1',
                                'active', 'main', 'P1', 'no', '30'], capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(saved.stdout)['status'], 'SAVED')
        checked = subprocess.run(['bash', wrapper, 'checkpoint', 'inspect', 'CHECK-1'],
                                 capture_output=True, text=True, check=True)
        result = json.loads(checked.stdout)
        self.assertEqual(result['unresolved_active'], ['main'])
        self.assertEqual(result['execution'], 'NONE')
        self.assertEqual(result['verification'], 'UNVERIFIED_CLAIMS')

    def test_agentctl_reconciles_automatic_checkpoint_without_execution(self):
        source = Path(__file__).resolve().parents[1]
        for name in ('tools/device-tests/agentctl', 'tools/agents/task_checkpoint.py', 'tools/agents/schedule_tasks.py'):
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, target)
        (self.root / '.gitignore').write_text('.runtime/\n__pycache__/\n')
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        subprocess.run(['git', '-C', str(self.root), 'add', '.'], check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                        'commit', '-q', '-m', 'base'], check=True)
        wrapper = str(self.root / 'tools/device-tests/agentctl')
        subprocess.run(['bash', wrapper, 'schedule', 'active', 'main', 'P1', 'no', '30'],
                       capture_output=True, text=True, check=True)
        result = subprocess.run(['bash', wrapper, 'checkpoint', 'reconcile', '--automatic', '--retry', 'main'],
                                capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data['status'], 'PAUSED_RECONCILIATION')
        self.assertTrue(data['inventory']['stop'])
        self.assertEqual(data['execution'], 'NONE')
        decision = subprocess.run(['bash', wrapper, 'schedule', '--request', data['request']],
                                  capture_output=True, text=True)
        self.assertEqual(decision.returncode, 0, decision.stdout + decision.stderr)
        self.assertEqual(json.loads(decision.stdout)['admitted'], [])

    def test_pending_tasks_may_have_changed_after_capture(self):
        inv = inventory()
        inv['active'] = []
        checkpoint.save(self.root, 'session1', inv)
        plan = checkpoint.inspect(self.root, 'session1')
        self.assertEqual(plan['status'], 'RECONCILIATION_REQUIRED')
        self.assertEqual(plan['pending_state_uncertain'], ['WORK-2'])
        self.assertEqual(plan['execution'], 'NONE')

    def test_invalid_captured_at_is_rejected_with_structured_fail(self):
        inv = {'active': [], 'pending': [], 'completed': [], 'stop': True}
        checkpoint.save(self.root, 'valid-control', inv)
        with patch.object(checkpoint, 'worktree_state', return_value='CLEAN'):
            control_report = checkpoint.inspect(self.root, 'valid-control')
            self.assertEqual(control_report['status'], 'MANUAL_REVIEW')
        target = self.root / '.runtime/agent-evidence/checkpoints/valid-control.json'
        payload = json.loads(target.read_text())
        for timestamp in ('2026-12-02T18:42:19Z', '2026-12-02T18:42:19+05:30'):
            target.write_text(json.dumps({**payload, 'captured_at': timestamp}))
            self.assertEqual(checkpoint.inspect(self.root, 'valid-control')['captured_at'], timestamp)
        for bad_value in ('not-a-date', '', '2026-12-02', '2026-12-02T18:42:19',
                          '2026-13-02T18:42:19+00:00', '2026-12-02T18:42:19+00:60',
                          '2026-12-02T18:42:19+24:00', 123):
            tampered = dict(payload)
            tampered['captured_at'] = bad_value
            bad_file = self.root / '.runtime/agent-evidence/checkpoints/bad-time.json'
            bad_file.write_text(json.dumps(tampered))
            os.chmod(bad_file, 0o600)
            with self.assertRaisesRegex(ValueError, 'captured_at'):
                checkpoint.inspect(self.root, 'bad-time')

    def test_agentctl_inspect_rejects_invalid_captured_at(self):
        source = Path(__file__).resolve().parents[1]
        for name in ('tools/device-tests/agentctl', 'tools/agents/task_checkpoint.py', 'tools/agents/schedule_tasks.py'):
            target = self.root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, target)
        subprocess.run(['git', 'init', '-q', str(self.root)], check=True)
        subprocess.run(['git', '-C', str(self.root), '-c', 'user.name=Test', '-c', 'user.email=test@example.invalid',
                        'commit', '-q', '--allow-empty', '-m', 'base'], check=True)
        wrapper = str(self.root / 'tools/device-tests/agentctl')
        subprocess.run(['bash', wrapper, 'checkpoint', 'save', 'CONTROL-1',
                        'active', 'main', 'P1', 'no', '30'], capture_output=True, text=True, check=True)
        control = subprocess.run(['bash', wrapper, 'checkpoint', 'inspect', 'CONTROL-1'],
                                 capture_output=True, text=True, check=True)
        self.assertEqual(json.loads(control.stdout)['status'], 'RECONCILIATION_REQUIRED')
        ckpt_dir = self.root / '.runtime/agent-evidence/checkpoints'
        payload = json.loads((ckpt_dir / 'CONTROL-1.json').read_text())
        payload['captured_at'] = 'not-a-date'
        bad_ckpt = ckpt_dir / 'BAD-TIME.json'
        bad_ckpt.write_text(json.dumps(payload))
        os.chmod(bad_ckpt, 0o600)
        failed = subprocess.run(['bash', wrapper, 'checkpoint', 'inspect', 'BAD-TIME'],
                                capture_output=True, text=True)
        self.assertEqual(failed.returncode, 1)
        data = json.loads(failed.stdout)
        self.assertEqual(data['status'], 'FAIL')
        self.assertIn('captured_at', data['error'])


if __name__ == '__main__':
    unittest.main()
