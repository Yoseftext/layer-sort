import importlib.util
from pathlib import Path
import unittest

path = Path(__file__).resolve().parents[1] / "tools/device-tests/move_markers.py"
spec = importlib.util.spec_from_file_location("move_markers", path)
markers = importlib.util.module_from_spec(spec)
spec.loader.exec_module(markers)


class MarkerTests(unittest.TestCase):
    def test_match_and_win(self):
        before = "old line\n"
        after = before + "12-01 12:00 I godot: LAYER_SORT_G2_MOVE 0 2 2\nLAYER_SORT_G2_WIN\n"
        result = markers.verify_delta(before, after, 0, 2, 2)
        self.assertEqual(result["status"], "MATCH")
        self.assertTrue(result["won_marker"])
        self.assertFalse(result["board_verified"])
        self.assertFalse(result["input_correlated_by_caller"])

    def test_uncertain_logs_never_match(self):
        old = "old line\n"
        cases = [old, "new buffer\n", old + "LAYER_SORT_G2_REJECT EMPTY_SOURCE\n",
                 old + "LAYER_SORT_G2_MOVE 1 0 2\n",
                 old + "LAYER_SORT_G2_MOVE 0 2 2\nLAYER_SORT_G2_MOVE 1 0 2\n",
                 old + "LAYER_SORT_G2_MOVE 0 2 2\nLAYER_SORT_G2_RESTART\n"]
        for after in cases:
            with self.subTest(after=after):
                self.assertEqual(markers.verify_delta(old, after, 0, 2, 2)["status"], "UNKNOWN")
        self.assertEqual(markers.verify_delta("partial", "partial and more", 0, 2, 2)["status"], "UNKNOWN")
        self.assertEqual(markers.verify_delta("", "LAYER_SORT_G2_MOVE 0 2 2\n", 0, 2, 2)["status"], "UNKNOWN")

    def test_bad_inputs_raise(self):
        for args in [(True, 2, 2), (0, 0, 1), (0, 1, 5)]:
            with self.assertRaises(ValueError):
                markers.verify_delta("", "", *args)


if __name__ == "__main__":
    unittest.main()
