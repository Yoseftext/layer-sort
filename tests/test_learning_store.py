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

def append_legacy_duplicate(root, task, **changes):
    store = root / '.runtime/agent-evidence/learning.jsonl'
    items = [json.loads(line) for line in store.read_text().splitlines()]
    item = next(item for item in items if item['task'] == task)
    with store.open('a') as output:
        output.write(json.dumps({**item, **changes}) + '\n')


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
            (root / 'result.log').write_text('evidence')
            subprocess.run(cmd + ['record', 'GAME-EVIDENCE', 'game', 'PASS', 'result.log', 'checked'],
                           check=True, capture_output=True, text=True)
            checked = subprocess.run(cmd + ['evidence', 'GAME-EVIDENCE'], check=True, capture_output=True, text=True)
            self.assertEqual(json.loads(checked.stdout)['integrity'], 'UNCHANGED')
            self.assertEqual(json.loads(checked.stdout)['observation_note'], 'checked')
            self.assertEqual(json.loads(checked.stdout)['verification'], 'UNVERIFIED_CLAIM')

    def test_evidence_integrity_detects_changed_and_missing_files_without_verifying_claim(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            evidence = root / 'result.log'
            evidence.write_text('observed output')
            learning.record(root, 'TASK-ONE', 'agents', 'PASS', 'result.log', 'checked')
            result = learning.evidence_status(root, 'TASK-ONE')
            self.assertEqual(result['integrity'], 'UNCHANGED')
            self.assertEqual(result['verification'], 'UNVERIFIED_CLAIM')
            self.assertEqual(result['category'], 'agents')
            self.assertEqual(result['claimed_status'], 'PASS')
            self.assertEqual(result['observation_note'], 'checked')
            self.assertTrue(result['recorded_at'])
            evidence.write_text('changed output')
            self.assertEqual(learning.evidence_status(root, 'TASK-ONE')['integrity'], 'CHANGED')
            evidence.unlink()
            self.assertEqual(learning.evidence_status(root, 'TASK-ONE')['integrity'], 'UNAVAILABLE')

    def test_retry_after_lost_response_does_not_append_twice(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            proof = root / 'result.log'
            proof.write_text('original evidence')
            args = (root, 'TASK-RETRY', 'agents', 'PASS', 'result.log', 'checked')
            first = learning.record(*args)
            self.assertEqual(learning.record(*args), first)
            self.assertEqual(learning.recent(root), [first])
            self.assertEqual(learning.evidence_status(root, 'TASK-RETRY')['integrity'], 'UNCHANGED')
            proof.write_text('different evidence')
            with self.assertRaisesRegex(ValueError, 'conflict'):
                learning.record(*args)
            self.assertEqual(learning.recent(root), [first])

    def test_duplicate_task_id_cannot_correlate_to_wrong_observation(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'result.log').write_text('first')
            learning.record(root, 'TASK-ONE', 'game', 'PASS', 'result.log', 'first')
            (root / 'result.log').write_text('second')
            append_legacy_duplicate(root, 'TASK-ONE', category='agents', note='second')
            with self.assertRaisesRegex(ValueError, 'ambiguous'):
                learning.evidence_status(root, 'TASK-ONE')

    def test_duplicate_visible_in_category_but_older_than_global_fifty_is_ambiguous(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'result.log').write_text('first')
            learning.record(root, 'TASK-DUPLICATE', 'game', 'PASS', 'result.log', 'first')
            for number in range(51):
                learning.record(root, f'AGENT-{number:03}', 'agents', 'UNKNOWN', 'none', 'claim')
            (root / 'result.log').write_text('second')
            append_legacy_duplicate(root, 'TASK-DUPLICATE', category='agents', note='second')
            self.assertEqual(len(learning.recent(root, 'game')), 1)
            with self.assertRaisesRegex(ValueError, 'ambiguous'):
                learning.evidence_status(root, 'TASK-DUPLICATE')

    def test_evidence_lookup_checks_complete_history_for_duplicates_and_old_tasks(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'result.log').write_text('observed')
            learning.record(root, 'TASK-OLD', 'game', 'PASS', 'result.log', 'claim')
            learning.record(root, 'TASK-DUPLICATE', 'game', 'PASS', 'result.log', 'claim')
            for number in range(400):
                learning.record(root, f'FILLER-{number:03}', 'agents', 'UNKNOWN', 'none', 'claim')
            self.assertGreater((root / '.runtime/agent-evidence/learning.jsonl').stat().st_size, 65536)
            self.assertEqual(learning.evidence_status(root, 'TASK-OLD')['verification'], 'UNVERIFIED_CLAIM')
            append_legacy_duplicate(root, 'TASK-DUPLICATE')
            with self.assertRaisesRegex(ValueError, 'ambiguous'):
                learning.evidence_status(root, 'TASK-DUPLICATE')

    def test_evidence_without_baseline_or_with_symlink_is_not_verified(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            learning.record(root, 'TASK-ONE', 'game', 'PASS', 'missing.log', 'claim')
            (root / 'missing.log').write_text('created later')
            self.assertEqual(learning.evidence_status(root, 'TASK-ONE')['integrity'], 'NO_BASELINE')
            (root / 'alias.log').symlink_to(root / 'missing.log')
            learning.record(root, 'TASK-TWO', 'game', 'PASS', 'alias.log', 'claim')
            self.assertEqual(learning.evidence_status(root, 'TASK-TWO')['integrity'], 'NO_BASELINE')
            with self.assertRaises(ValueError):
                learning.evidence_status(root, 'TASK-UNKNOWN')
            with (root / 'large.log').open('wb') as handle:
                handle.truncate(8 * 1024 * 1024 + 1)
            learning.record(root, 'TASK-LARGE', 'game', 'PASS', 'large.log', 'claim')
            self.assertEqual(learning.evidence_status(root, 'TASK-LARGE')['integrity'], 'NO_BASELINE')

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
