import base64
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location('checkpoint', Path(__file__).resolve().parents[1] / 'tools/agents/task_checkpoint.py')
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

class ReconcileTest(unittest.TestCase):
    def test_explicit_reconciliation_produces_paused_scheduler_request(self):
        with tempfile.TemporaryDirectory() as root, patch.object(c, 'git_head', return_value='a'*40), patch.object(c, 'worktree_state', return_value='CLEAN'):
            task = {'id':'task', 'priority':'P2', 'phone_mutation':False, 'writes':['tree:a'], 'depends_on':['old'], 'minutes':10}
            c.save(Path(root), 'one', {'active':[task], 'pending':[], 'completed':['old'], 'stop':False})
            result = c.reconcile(Path(root), 'one', done=['old'], retry=['task'])
            self.assertEqual(result['execution'], 'NONE')
            inv = c.scheduler.decode_request(result['request'])
            self.assertEqual(inv, {'active':[], 'pending':[task], 'completed':['old'], 'stop':True})
            self.assertEqual(c.scheduler.schedule(inv, None)['deferred']['task'], 'stop')

    def test_requires_exact_disposition_and_clean_matching_head(self):
        with tempfile.TemporaryDirectory() as root, patch.object(c, 'git_head', return_value='a'*40), patch.object(c, 'worktree_state', return_value='CLEAN'):
            task = {'id':'task', 'priority':'P2', 'phone_mutation':False, 'writes':[], 'depends_on':[], 'minutes':10}
            c.save(Path(root), 'one', {'active':[task], 'pending':[], 'completed':[], 'stop':False})
            for done, retry in (([], []), (['task'], ['task']), ([], ['other'])):
                with self.assertRaises(ValueError): c.reconcile(Path(root), 'one', done, retry)
            with patch.object(c, 'worktree_state', return_value='DIRTY'):
                with self.assertRaises(ValueError): c.reconcile(Path(root), 'one', [], ['task'])
            with patch.object(c, 'git_head', return_value='b'*40):
                with self.assertRaises(ValueError): c.reconcile(Path(root), 'one', [], ['task'])

if __name__ == '__main__': unittest.main()
