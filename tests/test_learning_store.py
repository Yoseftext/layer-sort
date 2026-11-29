import importlib.util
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
