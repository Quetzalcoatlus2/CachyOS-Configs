import os
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "ubuntu-thinkpad/.config/sway/scripts/battery-full-notify.sh"


def make_battery(root, name, status, capacity, present="1"):
    directory = root / name
    directory.mkdir()
    (directory / "status").write_text(status + "\n")
    (directory / "capacity").write_text(str(capacity) + "\n")
    (directory / "present").write_text(present + "\n")
    (directory / "type").write_text("Battery\n")
    return directory


def run_helper(root, supply_dir):
    # Source the script's functions without entering its sleep loop.
    helper = root / "helper.sh"
    helper.write_text(
        "#!/bin/sh\n"
        "sed -n '1,53p' \"$1\" > \"$2\"\n"
        ". \"$2\"\n"
        "batteries_full\n"
        "printf 'rc=%s count=%s\\n' \"$?\" \"$battery_count\"\n",
        encoding="utf-8",
    )
    helper.chmod(0o755)
    extracted = root / "extracted.sh"
    result = subprocess.run(
        ["sh", str(helper), str(SCRIPT), str(extracted)],
        env={**os.environ, "POWER_SUPPLY_DIR": str(supply_dir)},
        capture_output=True,
        text=True,
        timeout=20,
    )
    return result


class BatteryFullNotifyTests(unittest.TestCase):
    def test_single_full_battery_returns_true(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        make_battery(supply, "BAT0", "Full", 100)
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=0 count=1", result.stdout)

    def test_charging_below_full_returns_false(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        make_battery(supply, "BAT0", "Charging", 99)
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=1 count=1", result.stdout)

    def test_discharging_returns_false(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        make_battery(supply, "BAT0", "Discharging", 80)
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=1 count=1", result.stdout)

    def test_all_full_batteries_return_true_and_count(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        make_battery(supply, "BAT0", "Full", 100)
        make_battery(supply, "BAT1", "Full", 100)
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=0 count=2", result.stdout)

    def test_partial_battery_among_full_returns_false(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        make_battery(supply, "BAT0", "Full", 100)
        make_battery(supply, "BAT1", "Charging", 99)
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=1 count=2", result.stdout)

    def test_missing_battery_returns_false(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=1 count=0", result.stdout)

    def test_nonnumeric_capacity_returns_false(self):
        root = Path(tempfile.mkdtemp(prefix="battery-test-"))
        self.addCleanup(lambda: __import__("shutil").rmtree(root, ignore_errors=True))
        supply = root / "power_supply"
        supply.mkdir()
        make_battery(supply, "BAT0", "Charging", 100)
        (supply / "BAT0" / "capacity").write_text("abc\n")
        result = run_helper(root, supply)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rc=1 count=0", result.stdout)


if __name__ == "__main__":
    unittest.main()
