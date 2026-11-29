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
 def test_only_private_pending_candidates_surface_as_unverified(self):
  with tempfile.TemporaryDirectory() as d:
   root=Path(d);folder=root/'.runtime/agent-evidence';folder.mkdir(parents=True);p=folder/'capabilities.json'
   p.write_text(json.dumps({'state':'PENDING_REVIEW','added':['--example'],'removed':[],'verified':False}));os.chmod(p,0o600)
   self.assertEqual(scheduler.capability_notice(root),{'state':'PENDING_REVIEW','added':['--example'],'removed':[],'verified':False})
   os.chmod(p,0o644);self.assertIsNone(scheduler.capability_notice(root))
if __name__=='__main__':unittest.main()
