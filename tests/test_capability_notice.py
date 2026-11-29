import importlib.util
import json
import os
from pathlib import Path
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('scheduler', ROOT/'tools/agents/schedule_tasks.py')
scheduler=importlib.util.module_from_spec(spec);spec.loader.exec_module(scheduler)

class CapabilityNoticeTests(unittest.TestCase):
 def write_state(self, root, data):
  folder=root/'.runtime/agent-evidence';folder.mkdir(parents=True,exist_ok=True)
  p=folder/'capabilities.json';p.write_text(json.dumps(data));os.chmod(p,0o600)
  return p

 def test_notice_carries_cli_identity_for_research_handoff(self):
  with tempfile.TemporaryDirectory() as d:
   root=Path(d); state={'state':'PENDING_REVIEW','fingerprint':'a'*64,'version':'agy 1.5.15','added':['--example'],'removed':[],'verified':False}
   p=self.write_state(root,state)
   self.assertEqual(scheduler.capability_notice(root),{'state':'PENDING_REVIEW','fingerprint':'a'*64,'version':'agy 1.5.15','added':['--example'],'removed':[],'added_count':1,'removed_count':0,'verified':False})
   os.chmod(p,0o644);self.assertIsNone(scheduler.capability_notice(root))

 def test_missing_or_invalid_cli_identity_is_not_distributed(self):
  with tempfile.TemporaryDirectory() as d:
   root=Path(d);state={'state':'PENDING_REVIEW','added':['--example'],'removed':[]}
   self.write_state(root,state);self.assertIsNone(scheduler.capability_notice(root))
   state.update(fingerprint='bad',version='agy 1.0');self.write_state(root,state);self.assertIsNone(scheduler.capability_notice(root))

 def test_notice_discloses_omitted_candidates(self):
  with tempfile.TemporaryDirectory() as d:
   root=Path(d);state={'state':'PENDING_REVIEW','fingerprint':'a'*64,'version':'1.0','added':['--x'+str(i) for i in range(31)],'removed':[]}
   self.write_state(root,state);notice=scheduler.capability_notice(root)
   self.assertEqual(len(notice['added']),30);self.assertEqual(notice['added_count'],31)
if __name__=='__main__':unittest.main()
