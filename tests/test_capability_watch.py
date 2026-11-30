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


class CapabilityReversalTests(unittest.TestCase):
 def test_reverted_changes_are_not_stale_candidates(self):
  baseline=watch.reconcile(None,'a'*64,'1.0','  --alpha  A\n  --old  O\n')
  first=watch.reconcile(baseline,'b'*64,'1.1','  --alpha  A\n  --beta  B\n')
  result=watch.reconcile(first,'c'*64,'1.2','  --alpha  A\n  --old  O\n  --gamma  G\n')
  self.assertEqual(result['added'],['--gamma'])
  self.assertEqual(result['removed'],[])
  self.assertEqual(result['state'],'PENDING_REVIEW')
  self.assertFalse(result['verified'])
 def test_version_change_without_help_delta_still_requires_review(self):
  baseline=watch.reconcile(None,'a'*64,'1.0','  --alpha  A\n')
  first=watch.reconcile(baseline,'b'*64,'1.1','  --alpha  A\n  --beta  B\n')
  result=watch.reconcile(first,'c'*64,'1.2','  --alpha  A\n')
  self.assertEqual(result['added'],[])
  self.assertEqual(result['removed'],[])
  self.assertEqual(result['state'],'PENDING_REVIEW')
  self.assertFalse(result['verified'])


class CapabilityEvidenceTests(unittest.TestCase):
 def test_scan_records_narrow_probe_evidence_and_refreshes_legacy_state(self):
  import hashlib, json, os, tempfile
  from unittest.mock import patch
  with tempfile.TemporaryDirectory() as d:
   folder=Path(d); cli=folder/'agy';cli.touch()
   (folder/'cli.json').write_text(json.dumps({'target':str(cli),'sha256':'a'*64}))
   state=watch.reconcile(None,'a'*64,'old','  --agent  Agent\n')
   f=folder/'capabilities.json';f.write_text(json.dumps(state));os.chmod(f,0o600)
   with patch.dict(os.environ,{'SAFE_AGY_SESSION_CLI':str(cli)}), patch.object(watch,'capture',side_effect=['1.5.16\n','  --agent  Agent\n']):
    result=watch.scan(folder)
   self.assertFalse(result['verified'])
   self.assertEqual(result['probe_evidence']['fingerprint'],'a'*64)
   self.assertEqual(result['probe_evidence']['version']['status'],'PASS')
   self.assertEqual(result['probe_evidence']['help']['status'],'PASS')
   self.assertEqual(result['probe_evidence']['help']['text_sha256'],hashlib.sha256(b'  --agent  Agent\n').hexdigest())
   self.assertEqual(watch.read_state(folder),result)

 def test_empty_version_does_not_replace_earlier_evidence(self):
  import json, os, tempfile
  from unittest.mock import patch
  with tempfile.TemporaryDirectory() as d:
   folder=Path(d); cli=folder/'agy';cli.touch()
   (folder/'cli.json').write_text(json.dumps({'target':str(cli),'sha256':'b'*64}))
   original=watch.reconcile(None,'a'*64,'1','  --agent  Agent\n')
   f=folder/'capabilities.json';f.write_text(json.dumps(original));os.chmod(f,0o600)
   with patch.dict(os.environ,{'SAFE_AGY_SESSION_CLI':str(cli)}), patch.object(watch,'capture',side_effect=['','  --agent  Agent\n']):
    with self.assertRaises(ValueError):watch.scan(folder)
   self.assertEqual(watch.read_state(folder),original)

 def test_same_fingerprint_changed_help_does_not_attach_evidence_to_old_list(self):
  import json, os, tempfile
  from unittest.mock import patch
  with tempfile.TemporaryDirectory() as d:
   folder=Path(d);cli=folder/'agy';cli.touch()
   (folder/'cli.json').write_text(json.dumps({'target':str(cli),'sha256':'a'*64}))
   original=watch.reconcile(None,'a'*64,'1','  --agent  Agent\n')
   f=folder/'capabilities.json';f.write_text(json.dumps(original));os.chmod(f,0o600)
   with patch.dict(os.environ,{'SAFE_AGY_SESSION_CLI':str(cli)}), patch.object(watch,'capture',side_effect=['1\n','  --different  Changed\n']):
    with self.assertRaisesRegex(ValueError,'help changed'):watch.scan(folder)
   self.assertEqual(watch.read_state(folder),original)

 def test_real_subprocess_capture_writes_private_status_evidence(self):
  import json, os, tempfile
  from unittest.mock import patch
  with tempfile.TemporaryDirectory() as d:
   folder=Path(d);cli=folder/'agy';cli.touch()
   (folder/'cli.json').write_text(json.dumps({'target':str(cli),'sha256':'a'*64}))
   fake=folder/'fake-node'
   fake.write_text('#!/bin/sh\nif [ "$6" = "--version" ]; then printf "1.5.16\\n"; else printf "  --agent  Agent\\n" >&2; fi\n')
   fake.chmod(0o700)
   with patch.dict(os.environ,{'SAFE_AGY_SESSION_CLI':str(cli)}), patch.object(watch.shutil,'which',return_value=str(fake)):
    result=watch.scan(folder)
   self.assertEqual(result['version'],'1.5.16')
   self.assertIn('--agent',result['flags'])
   self.assertEqual(watch.read_state(folder)['probe_evidence']['fingerprint'],'a'*64)
   self.assertEqual((folder/'capabilities.json').stat().st_mode & 0o777,0o600)
   # The real wrapper reads the stored observation; it does not run the CLI.
   import shutil, subprocess
   root=folder/'project'; (root/'tools/agents').mkdir(parents=True); (root/'tools/device-tests').mkdir(parents=True)
   shutil.copy2(ROOT/'tools/agents/capability_watch.py',root/'tools/agents/capability_watch.py')
   shutil.copy2(ROOT/'tools/device-tests/agentctl',root/'tools/device-tests/agentctl')
   store=root/'.runtime/agent-evidence';store.mkdir(parents=True)
   shutil.copy2(folder/'capabilities.json',store/'capabilities.json')
   output=subprocess.run(['bash',str(root/'tools/device-tests/agentctl'),'capabilities','status'],capture_output=True,text=True,check=True)
   status=json.loads(output.stdout)
   self.assertEqual(status['probe_evidence']['fingerprint'],'a'*64)
   self.assertFalse(status['verified'])

class CapabilityCleanupTests(unittest.TestCase):
 def test_unresponsive_probe_is_force_stopped_and_reaped(self):
  import signal, subprocess
  from unittest.mock import Mock, patch, call
  child=Mock(pid=1234)
  child.poll.side_effect=[None, None]
  child.wait.side_effect=[subprocess.TimeoutExpired('probe', 5), 0]
  with patch.object(watch.os,'killpg') as kill:
   watch.stop_child(child)
  self.assertEqual(kill.call_args_list,[call(1234,signal.SIGTERM),call(1234,signal.SIGKILL)])
  self.assertEqual(child.wait.call_count,2)

if __name__=='__main__':unittest.main()
