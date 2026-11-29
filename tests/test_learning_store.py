import importlib.util
import json
import shutil
import subprocess
import tempfile
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('learning', ROOT / 'tools/agents/learning_store.py')
learning = importlib.util.module_from_spec(spec)
spec.loader.exec_module(learning)

class LearningStoreTests(unittest.TestCase):
    def test_record_and_retrieve_claims_without_treating_them_as_proof(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            first = learning.record(root, 'TASK-ONE', 'agents', 'PASS', 'logs/run.json', 'readme_checked')
            second = learning.record(root, 'TASK-TWO', 'game', 'UNKNOWN', 'none', 'needs_check')
            result = learning.recent(root)
            self.assertEqual([x['task'] for x in result], ['TASK-ONE', 'TASK-TWO'])
            self.assertEqual(first['verification'], 'UNVERIFIED_CLAIM')
            self.assertEqual(second['status'], 'UNKNOWN')
            self.assertEqual((root/'.runtime/agent-evidence/learning.jsonl').stat().st_mode & 0o777, 0o600)

    def test_recent_category_keeps_separate_streams_and_latest_fifty(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            learning.record(root, 'GAME-ONE', 'game', 'UNKNOWN', 'none', 'needs_check')
            for index in range(60):
                learning.record(root, f'AGENT-{index:03}', 'agents', 'PASS', 'none', 'claim')
            game = learning.recent(root, 'game')
            agents = learning.recent(root, 'agents')
            self.assertEqual([item['task'] for item in game], ['GAME-ONE'])
            self.assertEqual(len(agents), 50)
            self.assertEqual(agents[0]['task'], 'AGENT-010')
            self.assertEqual(learning.recent(root), agents)
            self.assertTrue(all(item['verification'] == 'UNVERIFIED_CLAIM' for item in agents + game))
            self.assertEqual(learning.recent(root, 'device'), [])
            with self.assertRaises(ValueError):
                learning.recent(root, 'invalid')

    def test_filtered_recent_rejects_non_object_entry(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            learning.record(root, 'TASK-ONE', 'game', 'PASS', 'none', 'claim')
            with (root / '.runtime/agent-evidence/learning.jsonl').open('ab') as output:
                output.write(b'[]\n')
            with self.assertRaises(ValueError):
                learning.recent(root, 'game')

    def test_agentctl_forwards_category_to_store(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for file in ('tools/agents/learning_store.py', 'tools/device-tests/agentctl'):
                (root / file).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / file, root / file)
            cmd = [str(root / 'tools/device-tests/agentctl'), 'learn']
            for task, category in [('GAME-ONE', 'game'), ('AGENT-ONE', 'agents')]:
                subprocess.run(cmd + ['record', task, category, 'UNKNOWN', 'none', 'claim'],
                               check=True, capture_output=True, text=True)
            result = subprocess.run(cmd + ['recent', 'game'], check=True, capture_output=True, text=True)
            self.assertEqual([item['task'] for item in json.loads(result.stdout)], ['GAME-ONE'])
            bad = subprocess.run(cmd + ['recent', 'invalid'], capture_output=True, text=True)
            self.assertNotEqual(bad.returncode, 0)

    def test_rejects_bad_values_and_symlinked_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            with self.assertRaises(ValueError):
                learning.record(root, 'TASK-ONE', 'agents', 'PASS', '../outside', 'bad')
            (root/'.runtime').symlink_to(Path(directory).parent, target_is_directory=True)
            with self.assertRaises((OSError, ValueError)):
                learning.record(root, 'TASK-ONE', 'agents', 'PASS', 'none', 'bad')

if __name__ == '__main__':
    unittest.main()
