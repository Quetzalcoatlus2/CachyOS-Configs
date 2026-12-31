import importlib.util
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "ubuntu-thinkpad/.config/sway/scripts/simulink-tile-fix.py"


def load_module():
    spec = importlib.util.spec_from_file_location("simulink_tile_fix", SCRIPT)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


tile_fix = load_module()


class SimulinkHelperTests(unittest.TestCase):
    def test_is_simulink_matches_class_and_name(self):
        self.assertTrue(tile_fix.is_simulink({
            "window_properties": {"class": "MATLAB"},
            "name": "Simulink - model",
        }))
        self.assertFalse(tile_fix.is_simulink({
            "window_properties": {"class": "MATLAB"},
            "name": "MATLAB R2026a",
        }))
        self.assertFalse(tile_fix.is_simulink({
            "window_properties": {"class": "firefox"},
            "name": "Simulink documentation",
        }))

    def test_is_simulink_handles_missing_fields(self):
        self.assertFalse(tile_fix.is_simulink({}))
        self.assertFalse(tile_fix.is_simulink({
            "window_properties": None,
            "name": "Simulink",
        }))

    def test_simulink_ids_in_walks_nodes_and_floating_nodes(self):
        tree = {
            "id": 10,
            "name": "root",
            "window_properties": {"class": "foot"},
            "nodes": [
                {
                    "id": 20,
                    "name": "Simulink - top",
                    "window_properties": {"class": "MATLAB"},
                    "nodes": [
                        {
                            "id": 21,
                            "name": "Simulink - nested",
                            "window_properties": {"class": "MATLAB R2026a"},
                            "nodes": [],
                        },
                    ],
                    "floating_nodes": [],
                },
            ],
            "floating_nodes": [
                {
                    "id": 30,
                    "name": "Simulink - floating",
                    "window_properties": {"class": "MATLAB"},
                    "nodes": [],
                    "floating_nodes": [],
                },
            ],
        }
        self.assertEqual(tile_fix.simulink_ids_in(tree, set()), {20, 21, 30})

    def test_simulink_ids_in_ignores_incomplete_nodes(self):
        tree = {
            "id": 1,
            "nodes": [{"name": "Simulink"}, {"id": 2, "window_properties": {"class": "MATLAB"}}],
            "floating_nodes": [],
        }
        self.assertEqual(tile_fix.simulink_ids_in(tree, set()), set())


if __name__ == "__main__":
    unittest.main()
