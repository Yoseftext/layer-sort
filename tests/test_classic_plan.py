import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("classic_plan", ROOT / "tools/device-tests/classic_plan.py")
planner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(planner)


class ClassicPlanTests(unittest.TestCase):
    def test_fixture_3_expected_sequence_and_board_unchanged(self):
        data = json.loads((ROOT / "content/levels/level_003.json").read_text())
        initial = json.loads(json.dumps(data))
        result = planner.plan(data)
        self.assertEqual(data, initial)
        self.assertEqual(result["execution"], "NOT_EXECUTED")
        self.assertFalse(result["observation_verified"])
        self.assertEqual([step["source"] for step in result["moves"]], [0, 1, 1])
        self.assertEqual([step["destination"] for step in result["moves"]], [2, 0, 2])
        self.assertEqual(result["moves"][-1]["expected_tubes_bottom_to_top"],
                         [[0, 0, 0, 0], [], [1, 1, 1, 1]])

    def test_inline_board_solves_without_device_and_validates_format(self):
        board = planner.parse_inline("0111_100_0")
        self.assertEqual(board["tubes_bottom_to_top"], [[0, 1, 1, 1], [1, 0, 0], [0]])
        result = planner.plan(board)
        self.assertEqual((result["moves"][0]["source"], result["moves"][0]["destination"]), (1, 2))
        self.assertEqual(result["execution"], "NOT_EXECUTED")
        for value in ("0111", "01111_x", "../file", "01__x", "01_x_", "0_x;adb"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                planner.parse_inline(value)

    def test_rejects_mechanics_invalid_state_and_budget(self):
        board = {"capacity": 4, "mechanics": [], "tubes_bottom_to_top": [[0, 0, 1, 1], [1, 1, 0, 0], []]}
        for invalid in (
            {**board, "mechanics": ["Circuit"]},
            {**board, "capacity": 3},
            {**board, "tubes_bottom_to_top": [[True, 0, 0, 0], []]},
            {**board, "tubes_bottom_to_top": [[0], []]},
        ):
            with self.assertRaises(ValueError):
                planner.plan(invalid)
        with self.assertRaises(ValueError):
            planner.plan(board, 1)
        with self.assertRaises(ValueError):
            planner.plan(board, 30001)


if __name__ == "__main__":
    unittest.main()
