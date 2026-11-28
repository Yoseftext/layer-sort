import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "tools/device-tests" / (name + ".py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module
planner, runner = load("classic_plan"), load("classic_runner")


class RunnerTests(unittest.TestCase):
    def setUp(self):
        self.plan = planner.plan({"capacity": 4, "mechanics": [],
                                  "tubes_bottom_to_top": [[0,0,1,1], [1,1,0,0], []]})
        self.boards = [self.plan["initial_tubes_bottom_to_top"]] + [
            item["expected_tubes_bottom_to_top"] for item in self.plan["moves"]]
        self.calls = []

    def test_success_uses_each_checkpoint(self):
        observations = iter(self.boards)
        result = runner.run(self.plan, lambda: {"status":"PASS","tubes_bottom_to_top":next(observations)},
                            lambda a,b: self.calls.append((a,b)) or {"status":"PASS","input_dispatched":True},
                            pause=lambda _: None)
        self.assertEqual(result["completed"], 3)
        self.assertEqual(result["status"], "PASS")
        self.assertEqual(self.calls, [(0,2), (1,0), (1,2)])

    def test_move_limit_returns_verified_partial_plan(self):
        observations = iter(self.boards[:3])
        result = runner.run(self.plan, lambda: {"status":"PASS","tubes_bottom_to_top":next(observations)},
                            lambda a,b: self.calls.append((a,b)) or {"status":"PASS","input_dispatched":True},
                            pause=lambda _: None, max_moves=2)
        self.assertEqual((result["status"], result["completed"], result["plan_complete"]), ("PASS",2,False))
        self.assertEqual(len(self.calls),2)

    def test_stops_before_input_on_wrong_initial_state(self):
        result = runner.run(self.plan, lambda: {"status":"PASS","tubes_bottom_to_top":[]},
                            lambda a,b: self.calls.append((a,b)), pause=lambda _: None)
        self.assertEqual(result["status"], "UNKNOWN")
        self.assertEqual(self.calls, [])

    def test_uncertain_input_and_mismatched_checkpoint_stop(self):
        result = runner.run(self.plan, lambda: {"status":"PASS","tubes_bottom_to_top":self.boards[0]},
                            lambda a,b: self.calls.append((a,b)) or {"status":"UNKNOWN"}, pause=lambda _: None)
        self.assertEqual(result["completed"], 0)
        self.assertEqual(len(self.calls), 1)
        observations = iter([self.boards[0], []])
        result = runner.run(self.plan, lambda: {"status":"PASS","tubes_bottom_to_top":next(observations)},
                            lambda a,b: self.calls.append((a,b)) or {"status":"PASS","input_dispatched":True},
                            pause=lambda _: None)
        self.assertEqual(result["status"], "UNKNOWN")
        self.assertEqual(result["completed"], 0)
        self.assertEqual(len(self.calls), 2)

    def test_tampered_checkpoint_and_bool_observation_are_rejected(self):
        bad = self.plan["moves"][1]["expected_tubes_bottom_to_top"]
        bad[0][0] = 1
        with self.assertRaises(ValueError):
            runner.run(self.plan, lambda: {}, lambda a,b:self.calls.append((a,b)), pause=lambda _:None)
        self.assertEqual(self.calls, [])
        self.setUp()
        observed = [[False, 0, 1, 1], [1, 1, 0, 0], []]
        result = runner.run(self.plan, lambda: {"status":"PASS","tubes_bottom_to_top":observed},
                            lambda a,b:self.calls.append((a,b)), pause=lambda _:None)
        self.assertEqual(result["status"], "UNKNOWN")
        self.assertEqual(self.calls, [])

    def test_invalid_later_step_fails_before_any_input(self):
        self.plan["moves"][2]["destination"] = 99
        with self.assertRaises(ValueError):
            runner.run(self.plan, lambda: {}, lambda a,b:self.calls.append((a,b)), pause=lambda _:None)
        self.assertEqual(self.calls, [])


if __name__ == "__main__":
    unittest.main()
