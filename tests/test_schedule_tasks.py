import base64
import importlib.util
import json
import subprocess
import sys
import unittest
from pathlib import Path

PATH = Path(__file__).resolve().parents[1] / 'tools/agents/schedule_tasks.py'
spec = importlib.util.spec_from_file_location('schedule_tasks', PATH)
scheduler = importlib.util.module_from_spec(spec)
assert spec.loader
spec.loader.exec_module(scheduler)


def task(name, priority='P3', phone=False, writes=(), deps=()):
    return {'id': name, 'priority': priority, 'phone_mutation': phone,
            'writes': list(writes), 'depends_on': list(deps), 'minutes': 30}


def snapshot(cap=3):
    return {'recommendation': {'parallel_tasks_including_main': cap,
                               'unknowns': ['model_quota'], 'reasons': ['sample']}}


class SchedulingTests(unittest.TestCase):
    def decide(self, active, pending, cap=3, completed=(), stop=False):
        return scheduler.schedule({'active': active, 'pending': pending,
                                   'completed': list(completed), 'stop': stop}, snapshot(cap))

    def test_prioritizes_main_and_support_and_reserves_main_slot(self):
        result = self.decide([], [task('research'), task('support', 'P2')], cap=2)
        self.assertEqual(result['admitted'], ['support'])
        self.assertEqual(result['deferred']['research'], 'capacity')
        result = self.decide([], [task('research'), task('main', 'P1')], cap=1)
        self.assertEqual(result['admitted'], ['main'])

    def test_release_frees_capacity_and_phone_claim(self):
        phone = task('phone-current', 'P1', phone=True)
        pending = [task('phone-next', 'P2', phone=True)]
        self.assertEqual(self.decide([phone], pending)['deferred']['phone-next'], 'phone_busy')
        result = self.decide([], pending, completed=['phone-current'])
        self.assertEqual(result['admitted'], ['phone-next'])

    def test_conflicting_phone_candidates_and_overlapping_write_claims(self):
        pending = [task('first', 'P2', phone=True, writes=['tree:src/game']),
                   task('phone', phone=True), task('writer', writes=['tree:src/game/code.gd']),
                   task('independent', writes=['other:src/game/code.gd'])]
        result = self.decide([task('main', 'P1')], pending, cap=5)
        self.assertEqual(result['admitted'], ['first', 'independent'])
        self.assertEqual(result['deferred']['phone'], 'phone_busy')
        self.assertEqual(result['deferred']['writer'], 'write_conflict')

    def test_unknown_snapshot_defers_background_and_reports_unknown(self):
        result = scheduler.schedule({'active': [], 'pending': [task('main', 'P1'), task('bg')],
                                     'completed': [], 'stop': False}, None)
        self.assertEqual(result['admitted'], ['main'])
        self.assertIn('resource_advisory', result['unknowns'])
        self.assertEqual(result['deferred']['bg'], 'capacity')
        self.assertIn('model_quota', self.decide([], [], 2)['unknowns'])

    def test_dependencies_backlog_stop_and_pressure(self):
        result = self.decide([task('main', 'P1'), task('old')],
                             [task('dependent', 'P2', deps=['done']), task('idea', 'P4')], cap=1)
        self.assertEqual(result['deferred']['dependent'], 'dependency')
        self.assertEqual(result['deferred']['idea'], 'backlog')
        self.assertEqual(result['pause_candidates'], ['old'])
        self.assertEqual(self.decide([], [task('x', 'P2')], stop=True)['deferred']['x'], 'stop')
        self.assertEqual(self.decide([], [task('x', 'P2', deps=['done'])], completed=['done'])['admitted'], ['x'])

    def test_command_accepts_canonical_bounded_request_and_rejects_shell_text(self):
        inv = {'active': [], 'pending': [task('main', 'P1')], 'completed': [], 'stop': False}
        token = base64.urlsafe_b64encode(json.dumps(inv).encode()).decode().rstrip('=')
        result = subprocess.run([sys.executable, '-I', str(PATH), '--request', token], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)['admitted'], ['main'])
        oversize = base64.urlsafe_b64encode((json.dumps(inv) + ' ' * 1200).encode()).decode().rstrip('=')
        for bad in ['x;touch', oversize, token + '=']:
            result = subprocess.run([sys.executable, '-I', str(PATH), '--request', bad], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(json.loads(result.stdout)['status'], 'FAIL')

    def test_plain_tokens_constructs_same_inventory_and_rejects_malformed(self):
        tokens = ['active', 'main', 'P1', 'no', '30', 'pending', 'research', 'P2', 'yes', '20', 'write', 'research', 'tree', 'src/game.gd', 'depends', 'research', 'ready', 'done', 'ready']
        inventory = scheduler.parse_tokens(tokens)
        self.assertEqual(inventory['active'], [task('main', 'P1')])
        self.assertEqual(inventory['pending'], [task('research', 'P2', True, ['tree:src/game.gd'], ['ready']) | {'minutes': 20}])
        result = subprocess.run([sys.executable, '-I', str(PATH), '--tokens', *tokens], capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        response = json.loads(result.stdout)
        self.assertIn('research', response['admitted'] + list(response['deferred']))
        for bad in [['pending', 'x'], ['done', 'x;touch'], ['write', 'missing', 'tree', 'src'], ['stop'] * 300]:
            with self.assertRaises(ValueError):
                scheduler.parse_tokens(bad)

    def test_rejects_conflicting_active_write_claims_and_duplicate_json_keys(self):
        inv = {'active': [task('one', writes=['tree:src']), task('two', writes=['tree:src/file'])], 'pending': [], 'completed': [], 'stop': False}
        with self.assertRaises(ValueError):
            scheduler.schedule(inv, snapshot())
        token = base64.urlsafe_b64encode(b'{"stop":false,"stop":true,"active":[],"pending":[],"completed":[]}').decode().rstrip('=')
        with self.assertRaises(ValueError):
            scheduler.decode_request(token)

    def test_rejects_duplicate_ids_and_unbounded_or_ambiguous_claims(self):
        for inv in [
            {'active': [task('same', 'P1')], 'pending': [task('same')], 'completed': [], 'stop': False},
            {'active': [], 'pending': [{**task('x'), 'minutes': 0}], 'completed': [], 'stop': False},
            {'active': [], 'pending': [task('x', writes=['tree:../x'])], 'completed': [], 'stop': False},
        ]:
            with self.assertRaises(ValueError):
                scheduler.schedule(inv, snapshot())


if __name__ == '__main__':
    unittest.main()
