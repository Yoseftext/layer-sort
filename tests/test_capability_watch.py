import importlib.util
import unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('watch', ROOT/'tools/agents/capability_watch.py')
watch=importlib.util.module_from_spec(spec)
spec.loader.exec_module(watch)
class CapabilityWatchTests(unittest.TestCase):
 def test_change_is_candidate_not_verified_and_persists_until_review(self):
  first=watch.reconcile(None,'a'*64,'1.0','  --alpha  One\n  agents  Agents\n')
  self.assertEqual(first['state'],'BASELINE')
  new=watch.reconcile(first,'b'*64,'1.1','  --alpha  One\n  --beta  Two\n  agents  Agents\n')
  self.assertEqual(new['state'],'PENDING_REVIEW')
  self.assertIn('--beta',new['added'])
  self.assertFalse(new['verified'])
  self.assertEqual(watch.reconcile(new,'b'*64,'1.1','')['state'],'PENDING_REVIEW')
 def test_invalid_fingerprint_rejected(self):
  with self.assertRaises(ValueError):watch.reconcile(None,'bad','1','')

class CapabilityProbeOutputTests(unittest.TestCase):
 def test_help_may_come_from_stderr_and_empty_baseline_is_rescanned(self):
  help_text=watch.probe_text(b'', b'Usage of agy:\n  --agent  Select agent\n  agents  List agents\n', ['--help'])
  empty={'fingerprint':'a'*64,'flags':[],'commands':[],'state':'BASELINE'}
  result=watch.reconcile(empty,'a'*64,'1.5',help_text)
  self.assertIn('--agent',result['flags'])
  self.assertIn('agents',result['commands'])
  self.assertEqual(result['state'],'BASELINE')

class CapabilityHistoryTests(unittest.TestCase):
 def test_pending_changes_are_not_lost_on_another_cli_update(self):
  baseline=watch.reconcile(None,'a'*64,'1.0','  --alpha  A\n')
  first=watch.reconcile(baseline,'b'*64,'1.1','  --alpha  A\n  --beta  B\n')
  second=watch.reconcile(first,'c'*64,'1.2','  --alpha  A\n  --beta  B\n  --gamma  C\n')
  self.assertEqual(second['added'],['--beta','--gamma'])
  self.assertEqual(second['state'],'PENDING_REVIEW')

if __name__=='__main__':unittest.main()
