import sys
from pathlib import Path
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools/device-tests"))
import session_dispatch as dispatch


class FastTapTests(unittest.TestCase):
    def test_exact_serial_dimensions_focus_and_tap(self):
        with patch.object(dispatch.device, "screen_size", return_value=(720, 1600)), \
             patch.object(dispatch.device, "focused_package", return_value=dispatch.device.PACKAGE_ID), \
             patch.object(dispatch.device, "adb_call", return_value="") as adb:
            result = dispatch.dispatch_session_tap_locked("approved-serial", 232, 800)
            self.assertEqual(result["status"], "PASS")
            self.assertFalse(result["game_response_verified"])
            adb.assert_called_once_with("approved-serial", ["shell","input","tap","232","800"], timeout=8.0)

    def test_focus_dimensions_and_coordinates_stop_input(self):
        for dimensions, focus, x in [
            ((720,1600), "other.package", 232),
            ((1600,720), dispatch.device.PACKAGE_ID, 232),
            ((720,1600), dispatch.device.PACKAGE_ID, True),
            ((720,1600), dispatch.device.PACKAGE_ID, 720),
        ]:
            with self.subTest(dimensions=dimensions, focus=focus, x=x), \
                 patch.object(dispatch.device, "screen_size", return_value=dimensions), \
                 patch.object(dispatch.device, "focused_package", return_value=focus), \
                 patch.object(dispatch.device, "adb_call") as adb:
                with self.assertRaises(dispatch.DispatchError):
                    dispatch.dispatch_session_tap_locked("approved-serial", x, 800)
                adb.assert_not_called()

    def test_adb_timeout_is_not_converted_to_success(self):
        with patch.object(dispatch.device, "screen_size", return_value=(720,1600)), \
             patch.object(dispatch.device, "focused_package", return_value=dispatch.device.PACKAGE_ID), \
             patch.object(dispatch.device, "adb_call", side_effect=TimeoutError):
            with self.assertRaises(TimeoutError):
                dispatch.dispatch_session_tap_locked("approved-serial", 232, 800)


if __name__ == "__main__":
    unittest.main()
