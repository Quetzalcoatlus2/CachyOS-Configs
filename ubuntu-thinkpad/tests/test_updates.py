import json
import os
from pathlib import Path
import pty
import select
import subprocess
import tempfile
import time
import unittest


SCRIPTS = Path(__file__).resolve().parents[1] / ".config/waybar/scripts"


class UpdateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = dict(
            os.environ,
            PATH=f"{self.root}:/usr/bin:/bin",
            UPDATE_ALL_NO_PAUSE="1",
            UPDATE_ALL_NO_BANNER="1",
            CALLS=str(self.root / "calls"),
            XDG_STATE_HOME=str(self.root / "state"),
            XDG_RUNTIME_DIR=str(self.root),
        )
        self.stub("fuser", "exit 1")
        self.stub("lsof", "exit 1")
        self.stub("pgrep", "exit 1")
        self.stub("sudo", 'printf "%s\\n" "$*" >> "$CALLS"\nexit "${SUDO_RC:-0}"')
        self.stub("notify-send", 'printf "NOTIFY: %s\\n" "$*" >> "$CALLS"')

    def stub(self, name, body):
        path = self.root / name
        path.write_text("#!/bin/sh\n" + body + "\n")
        path.chmod(0o755)

    def run_script(self, name, *args):
        return subprocess.run(
            ["bash", str(SCRIPTS / name), *args],
            env=self.env, text=True, capture_output=True,
        )

    def test_counts_and_thresholds(self):
        for count, expected in [(0, "updated"), (1, "low"), (10, "low"),
                                (11, "medium"), (35, "medium"), (36, "high")]:
            with self.subTest(count=count):
                self.stub("apt-get", f"i=0; while [ $i -lt {count} ]; do echo 'Inst pkg'; i=$((i+1)); done")
                result = self.run_script("updates.sh")
                self.assertEqual(result.returncode, 0, result.stderr)
                data = json.loads(result.stdout)
                self.assertEqual(data["class"], expected)
                self.assertEqual(data["text"], f"📦{count}")

    def test_check_failure_is_not_zero_updates(self):
        self.stub("apt-get", "echo 'E: \"bad\" <index> & unavailable' >&2\nexit 100")
        result = self.run_script("updates.sh")
        self.assertEqual(result.returncode, 0)
        data = json.loads(result.stdout)
        self.assertEqual(data["class"], "error")
        self.assertEqual(data["text"], "📦?")
        self.assertIn("&lt;index&gt;", data["tooltip"])
        self.assertIn("exit 100", data["tooltip"])

    def test_dry_run_never_uses_sudo(self):
        self.stub("apt-get", 'printf "%s\\n" "$*"')
        result = self.run_script("update-all.sh", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("-s --with-new-pkgs upgrade", result.stdout)
        self.assertFalse((self.root / "calls").exists())

    def test_partial_source_is_explained_without_marker(self):
        self.stub("apt-get", "echo 'W: Unable to read /etc/apt/sources.list - open (13: Permission denied)' >&2\necho 'Inst pkg'")
        result = self.run_script("updates.sh")
        self.assertEqual(result.returncode, 0)
        data = json.loads(result.stdout)
        self.assertEqual(data["class"], "low")
        self.assertEqual(data["text"], "📦1")
        self.assertIn("Unable to read", data["tooltip"])
        self.assertIn("Partial count", data["tooltip"])

    def test_other_warnings_are_errors(self):
        self.stub("apt-get", "echo 'W: Unable to read /etc/apt/sources.list' >&2\necho 'Inst pkg'")
        data = json.loads(self.run_script("updates.sh").stdout)
        self.assertEqual(data["class"], "error")

    def test_simulation_allows_new_dependencies(self):
        self.stub("apt-get", 'printf "%s\\n" "$*" >> "$CALLS"')
        self.run_script("updates.sh")
        self.assertEqual((self.root / "calls").read_text().splitlines(),
                         ["-s --with-new-pkgs upgrade"])

    def test_refresh_failure_stops_upgrade(self):
        self.env["SUDO_RC"] = "100"
        result = self.run_script("update-all.sh")
        self.assertEqual(result.returncode, 1)
        self.assertIn("sudo authentication failed", result.stderr)
        self.assertIn("failed (exit 1)", result.stderr)
        self.assertEqual((self.root / "calls").read_text().splitlines(), ["-v"])

    def test_updater_busy_aborts(self):
        self.stub("pgrep", 'case "$*" in *apt-get*) printf "%s\\n" "4241 apt-get -s --with-new-pkgs upgrade" "4242 apt-get --with-new-pkgs upgrade" ;; *) exit 1 ;; esac')
        self.stub("apt-get", 'printf "%s\\n" "$*" >> "$CALLS"')
        result = self.run_script("update-all.sh")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Another updater is running: 4242 apt-get --with-new-pkgs upgrade", result.stderr)
        self.assertNotIn("Another updater is running: 4241", result.stderr)
        self.assertFalse((self.root / "calls").exists())

    def test_widget_simulation_does_not_block_dry_run(self):
        self.stub("pgrep", 'case "$*" in *apt-get*) echo "4242 /usr/bin/apt-get -s --with-new-pkgs upgrade" ;; *) exit 1 ;; esac')
        self.stub("apt-get", "exit 0")
        result = self.run_script("update-all.sh", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("skipped (dry-run)", result.stdout)
        self.assertFalse((self.root / "calls").exists())

    def test_completed_workflow_releases_lock_before_terminal_pause(self):
        self.stub("apt-get", "exit 0")
        master, slave = pty.openpty()
        try:
            with subprocess.Popen(
                ["bash", str(SCRIPTS / "update-all.sh"), "--dry-run"],
                env=dict(self.env, UPDATE_ALL_NO_PAUSE="0"),
                stdin=slave, stdout=slave, stderr=slave,
            ) as workflow:
                try:
                    output = bytearray()
                    deadline = time.monotonic() + 10
                    while b"Press any key to close..." not in output:
                        ready, _, _ = select.select([master], [], [], max(0, deadline - time.monotonic()))
                        self.assertTrue(ready, output.decode(errors="replace"))
                        output.extend(os.read(master, 4096))
                    result = self.run_script("update-all.sh", "--dry-run")
                    self.assertEqual(result.returncode, 0, result.stderr)
                    os.write(master, b"x\n")
                    self.assertEqual(workflow.wait(timeout=5), 0)
                finally:
                    if workflow.poll() is None:
                        workflow.terminate()
        finally:
            os.close(slave)
            os.close(master)

    def test_idle_packagekit_does_not_block_dry_run(self):
        self.stub("pgrep", 'case "$*" in *packagekitd*) echo "4242 packagekitd" ;; *) exit 1 ;; esac')
        self.stub("apt-get", "exit 0")
        result = self.run_script("update-all.sh", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_security_and_keptback_listed(self):
        self.stub("apt-get", (
            'case "$*" in '
            '*-s*upgrade*) printf "Inst secpkg (1.0 Ubuntu:22.04/jammy-security [amd64])\\n\\nThe following packages have been kept back:\\n  heldpkg1 heldpkg2\\n" ;; '
            'esac'
        ))
        result = self.run_script("update-all.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Security updates in plan:", result.stdout)
        self.assertIn("secpkg", result.stdout)
        self.assertIn("Kept back", result.stdout)
        self.assertIn("heldpkg1", result.stdout)

    def test_widget_last_checked(self):
        self.stub("apt-get", "echo 'Inst pkg'")
        result = self.run_script("updates.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertIn("Last checked:", data["tooltip"])

    def test_upgrade_follows_refresh(self):
        result = self.run_script("update-all.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.root / "calls").read_text().splitlines(),
                         ["-v", "apt-get -o APT::Update::Error-Mode=any update",
                          "NEEDRESTART_MODE=l apt-get --with-new-pkgs upgrade"])

    def test_only_safe_user_service_can_restart_without_a_prompt(self):
        source = (SCRIPTS / "update-all.sh").read_text()
        start = source.index("restart_safe_user_service()")
        end = source.index("\nservice_diagnostic()", start)
        policy = source[start:end]
        self.stub("systemctl", (
            'case "$2" in '
            'show) printf "Id=%s\\nRefuseManualStop=no\\nBoundBy=%s\\n" "$3" "${DEPENDENT:-}" ;; '
            'try-restart) printf "%s\\n" "$*" >> "$CALLS" ;; '
            'is-active) exit 0 ;; '
            '*) exit 1 ;; esac'
        ))
        for unit, dependent, expected in [
            ("dbus.service", "", 2),
            ("xdg-desktop-portal.service", "", 2),
            ("pipewire.service", "", 2),
            ("tracker-miner-fs-3.service", "graphical-session.target", 2),
            ("tracker-miner-fs-3.service", "", 0),
        ]:
            with self.subTest(unit=unit, dependent=dependent):
                result = subprocess.run(
                    ["bash", "-c", policy + '\nrestart_safe_user_service "$1"', "_", unit],
                    env=dict(self.env, DEPENDENT=dependent), stdin=subprocess.DEVNULL,
                    text=True, capture_output=True,
                )
                self.assertEqual(result.returncode, expected, result.stderr)
        self.assertEqual((self.root / "calls").read_text().splitlines(),
                         ["--user try-restart tracker-miner-fs-3.service"])

    def test_security_listing_and_fwupd_reboot(self):
        self.stub("apt-get", (
            'case "$*" in '
            '*-s*upgrade*) printf "Inst secpkg (1.0 Ubuntu:22.04/jammy-security [amd64])\\nInst plainpkg (2.0 Ubuntu:22.04/jammy [amd64])\\n" ;; '
            'esac'
        ))
        self.stub("fwupdmgr", 'echo "  Update State: Needs reboot"')
        result = self.run_script("update-all.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Security updates in plan:", result.stdout)
        self.assertIn("secpkg", result.stdout)
        self.assertNotIn("plainpkg", result.stdout.split("Security updates in plan:")[1].split("Refresh indexes")[0])
        combined = result.stdout + result.stderr
        self.assertIn("fwupd reports", combined)
        self.assertIn("recommended", result.stdout)

    def test_simulation_failure_in_summary(self):
        self.stub("apt-get", 'echo "E: broken index" >&2; exit 100')
        result = self.run_script("update-all.sh", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("APT simulation failed (exit 100)", result.stdout + result.stderr)

    def test_state_change_notifies_once(self):
        self.stub("apt-get", "echo 'Inst pkg1'; echo 'Inst pkg2'")
        result = self.run_script("updates.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("NOTIFY", (self.root / "calls").read_text() if (self.root / "calls").exists() else "")
        self.stub("apt-get", "echo 'Inst pkg1'; echo 'Inst pkg2'; echo 'Inst pkg3'")
        result = self.run_script("updates.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = (self.root / "calls").read_text()
        self.assertIn("NOTIFY:", calls)
        self.assertIn("changed: 3", calls)
        result = self.run_script("updates.sh")
        self.assertEqual(result.returncode, 0, result.stderr)
        # Unchanged set: no second notification.
        self.assertEqual((self.root / "calls").read_text().count("NOTIFY:"), 1)

    def test_autoremove_listing_in_dry_run(self):
        self.stub("apt-get", (
            'case "$*" in '
            '*autoremove*) printf "The following packages will be REMOVED:\\n  libold1 libold2\\n\\n0 upgraded, 0 newly installed, 2 to remove and 0 not upgraded.\\n" ;; '
            '*) echo "Inst pkg" ;; '
            'esac'
        ))
        result = self.run_script("update-all.sh", "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("libold1", result.stdout)
        self.assertIn("dry-run (2 listed)", result.stdout)
        self.assertTrue(result.stdout.count("libold1") >= 1)
        self.assertFalse((self.root / "calls").exists())

    def test_bad_arguments(self):
        result = self.run_script("update-all.sh", "--dry-run", "extra")
        self.assertEqual(result.returncode, 2)
        self.assertFalse((self.root / "calls").exists())


if __name__ == "__main__":
    unittest.main()
