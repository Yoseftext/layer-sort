import importlib.util
import unittest
from pathlib import Path

MODULE = Path(__file__).resolve().parents[1] / ".agents/plugins/layer-sort-agent-kit/scripts/resource_snapshot.py"
spec = importlib.util.spec_from_file_location("resource_snapshot", MODULE)
resource = importlib.util.module_from_spec(spec)
assert spec.loader
spec.loader.exec_module(resource)


class ResourceSnapshotTests(unittest.TestCase):
    def setUp(self):
        self.sample = {
            "cpu": {"available_logical_cpus": 4, "one_minute_load_average": 1},
            "memory": {"host_total_bytes": 8 * 1024 * resource.MIB,
                       "host_available_bytes": 4 * 1024 * resource.MIB,
                       "process_limit_status": "unlimited_visible"},
            "thermal": {"cpu_sensor_samples_celsius": []},
            "battery": {"percent": 60, "status": "discharging"},
        }

    def test_unknown_telemetry_is_visible_not_invented(self):
        result = resource.recommend(self.sample)
        self.assertEqual(result["parallel_tasks_including_main"], 4)
        self.assertIn("model_quota", result["unknowns"])
        self.assertIn("cpu_temperature", result["unknowns"])

    def test_low_battery_and_high_load_reduce_parallelism(self):
        self.sample["battery"] = {"percent": 5, "status": "discharging"}
        self.assertEqual(resource.recommend(self.sample)["parallel_tasks_including_main"], 1)
        self.sample["battery"] = {"percent": None, "status": "unknown"}
        self.sample["cpu"]["one_minute_load_average"] = 8
        self.assertEqual(resource.recommend(self.sample)["parallel_tasks_including_main"], 1)

    def test_unknown_memory_limit_uses_conservative_advice(self):
        self.sample["memory"]["process_limit_status"] = "unknown_not_resolved"
        result = resource.recommend(self.sample)
        self.assertLessEqual(result["parallel_tasks_including_main"], 2)
        self.assertIn("process_memory_limit", result["unknowns"])


if __name__ == "__main__":
    unittest.main()
