import json
import os
from pathlib import Path
import pwd
import shutil
import subprocess
import tempfile
import time
import unittest


REPO = Path(__file__).resolve().parents[1]
SCRIPTS = REPO / "home/.config/waybar/scripts"
UPDATE = SCRIPTS / "update-all.sh"
CHECK = SCRIPTS / "check-updates.sh"


def make_stub(bindir, name, body):
    path = bindir / name
    path.write_text("#!/usr/bin/env bash\n" + body + "\n", encoding="utf-8")
    path.chmod(0o755)


def child_kwargs(root):
    """Run scripts as an unprivileged user when the test runner is root.

    CI runs the suite inside a root Arch container, while the update scripts
    take the non-root sudo path. Drop to nobody so that path is exercised.
    """
    if os.geteuid() != 0:
        return {}
    try:
        entry = pwd.getpwnam("nobody")
        uid, gid = entry.pw_uid, entry.pw_gid
    except KeyError:
        uid = gid = 65534
    for dirpath, _, filenames in os.walk(root):
        os.chown(dirpath, uid, gid)
        for filename in filenames:
            os.chown(os.path.join(dirpath, filename), uid, gid)
    return {"user": uid, "group": gid, "extra_groups": []}


def run_script(script, root, env, *args):
    return subprocess.run(
        ["bash", str(script), *args],
        env=env,
        text=True,
        capture_output=True,
        timeout=30,
        **child_kwargs(root),
    )


def snapshot_text(epoch, counts=(6, 2, 1), devel=2, packages=("[repo] pkg 1 -> 2",)):
    local = time.strftime("%Y-%m-%d %H:%M", time.localtime(epoch))
    lines = [
        "version=1",
        f"checked_epoch={epoch}",
        f"checked_local={local}",
        f"repo={counts[0]}",
        f"aur={counts[1]}",
        f"flatpak={counts[2]}",
        f"devel={devel}",
        "flatpak_available=1",
        "flatpak_state=",
        "packages_begin",
        *packages,
        "packages_end",
    ]
    return "\n".join(lines) + "\n"


def setup_update_env(root, snapshot=True, checked_epoch=None, packages=(),
                     counts=(6, 2, 1), devel=2):
    bindir = root / "bin"
    bindir.mkdir()
    state = root / "state"
    wb = state / "waybar-updates"
    wb.mkdir(parents=True)
    log = root / "calls.log"
    log.write_text("", encoding="utf-8")
    run_dir = root / "run"
    run_dir.mkdir()
    if snapshot:
        epoch = int(time.time()) if checked_epoch is None else checked_epoch
        (wb / "snapshot").write_text(
            snapshot_text(epoch, counts=counts, devel=devel, packages=packages),
            encoding="utf-8",
        )
    env = dict(
        os.environ,
        PATH=f"{bindir}:/usr/bin:/bin",
        XDG_STATE_HOME=str(state),
        XDG_RUNTIME_DIR=str(run_dir),
        UPDATE_ALL_NO_PAUSE="1",
        UPDATE_ALL_NO_BANNER="1",
        PACMAN_DB_LOCK=str(root / "no-pacman.lck"),
        UPDATE_ALL_SCENEFX_HELPER=str(root / "no-scenefx-helper"),
        CALLS=str(log),
    )
    make_stub(bindir, "pgrep", "exit 1")
    make_stub(bindir, "sudo", r'''printf '%s sudo %s\n' "$(date +%s.%N)" "$*" >> "$CALLS"
if [[ $1 == -v ]]; then exit 0; fi
if [[ $1 == paccache ]]; then echo "==> finished dry run: 0 candidates"; exit 0; fi
exit 0''')
    make_stub(bindir, "paru", r'''printf '%s paru %s\n' "$(date +%s.%N)" "$*" >> "$CALLS"
case "$1" in
  -Syu|--pacman) echo "PARU_UPGRADE_OK"; exit 0 ;;
  -Qum) printf 'aurpkg 1.0-1 -> 1.1-1\n'; exit 0 ;;
  -Qmq) printf 'foo-git\nbar\n'; exit 0 ;;
esac
exit 0''')
    make_stub(bindir, "checkupdates", r'''printf '%s checkupdates %s\n' "$(date +%s.%N)" "$*" >> "$CALLS"
printf 'repo1 1.0-1 -> 1.1-1\nrepo2 2.0-1 -> 2.1-1\nrepo3 3.0-1 -> 3.1-1\n'
exit 0''')
    make_stub(bindir, "flatpak", r'''printf '%s flatpak %s\n' "$(date +%s.%N)" "$*" >> "$CALLS"
exit 0''')
    make_stub(bindir, "pacdiff", "exit 0")
    make_stub(bindir, "lsof", "exit 0")
    make_stub(bindir, "systemctl", "exit 0")
    make_stub(bindir, "fwupdmgr", "exit 0")
    make_stub(bindir, "notify-send", "exit 0")
    return env, log, wb


def setup_check_env(root):
    bindir = root / "bin"
    bindir.mkdir()
    state = root / "state"
    notify_log = root / "notify.log"
    env = dict(
        os.environ,
        PATH=f"{bindir}:/usr/bin:/bin",
        XDG_STATE_HOME=str(state),
        NOTIFY_LOG=str(notify_log),
        PACMAN_DB_LOCK=str(root / "no-pacman.lck"),
    )
    make_stub(bindir, "checkupdates", r"printf 'pkgA 1.0-1 -> 1.1-1\npkgB 2 -> 3\n'")
    make_stub(bindir, "paru", r'''case "$1" in
 -Qum) printf 'aurPkg 1 -> 2\n'; exit 0 ;;
 -Qmq) printf 'swayfx-git\nscenefx-git\nnormal\n'; exit 0 ;;
esac
exit 0''')
    make_stub(bindir, "flatpak", r"printf 'org.example.App\n'")
    make_stub(bindir, "notify-send", r'''printf '%s\n' "$*" >> "$NOTIFY_LOG"''')
    return env, notify_log, state


class WaybarUpdateTests(unittest.TestCase):
    def make_root(self):
        root = Path(tempfile.mkdtemp(prefix="waybar-update-test-"))
        self.addCleanup(shutil.rmtree, root, ignore_errors=True)
        return root

    def test_cached_snapshot_renders_before_sudo(self):
        root = self.make_root()
        packages = [
            "[repo] repo1 1.0-1 -> 1.1-1",
            "[repo] repo2 2.0-1 -> 2.1-1",
            "[repo] repo3 3.0-1 -> 3.1-1",
            "[repo] linux 6.1 -> 6.2",
            "[repo] firefox 1 -> 2",
            "[repo] foo 1 -> 2",
            "[aur] brave-nightly-bin 1 -> 2",
            "[aur] swayfx-git 1 -> 2",
            "[flatpak] org.example.App",
        ]
        env, log, _ = setup_update_env(
            root, packages=packages, counts=(6, 2, 1), devel=2
        )
        result = run_script(UPDATE, root, env)
        self.assertEqual(result.returncode, 0, result.stderr)

        calls = log.read_text(encoding="utf-8").splitlines()
        sudo_lines = [line for line in calls if " sudo -v" in line]
        self.assertTrue(sudo_lines, calls)
        sudo_line = sudo_lines[0]
        self.assertEqual(calls[0], sudo_line)
        sudo_ts = float(sudo_line.split()[0])
        for line in calls:
            timestamp = float(line.split()[0])
            if timestamp < sudo_ts:
                self.assertNotIn("checkupdates", line)
                self.assertNotIn("paru -Qum", line)
                self.assertNotIn("paru -Qmq", line)
        self.assertTrue(
            any(" paru " in line and "--pacman" in line for line in calls[1:]),
            calls,
        )
        self.assertIn("Repository (6):", result.stdout)
        self.assertIn("repo1 1.0-1 -> 1.1-1", result.stdout)
        self.assertIn("AUR (2):", result.stdout)
        self.assertIn("brave-nightly-bin 1 -> 2", result.stdout)
        self.assertIn("2 devel package(s) tracked", result.stdout)
        self.assertIn("Flatpak (1):", result.stdout)
        self.assertIn("org.example.App", result.stdout)
        self.assertIn("Last checked", result.stdout)
        self.assertIn("(cached)", result.stdout)
        self.assertIn("Updates at start", result.stdout)
        self.assertLess(
            result.stdout.index("Available updates"),
            result.stdout.index("Arch news"),
        )
        self.assertLess(
            result.stdout.index("Arch news"),
            result.stdout.index("== Upgrade =="),
        )

    def test_missing_snapshot_falls_back_without_fake_counts(self):
        root = self.make_root()
        env, log, _ = setup_update_env(root, snapshot=False)
        result = run_script(UPDATE, root, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = log.read_text(encoding="utf-8").splitlines()
        self.assertTrue(calls[0].split(" ", 1)[1].startswith("sudo -v"), calls[:3])
        self.assertIn("No cached update list", result.stdout)
        self.assertNotIn("Repository updates", result.stdout)
        self.assertIn("Updates at start", result.stdout)
        self.assertIn("not cached", result.stdout)

    def test_malformed_snapshots_fall_back(self):
        epoch = int(time.time())
        base = snapshot_text(epoch)
        variants = {
            "truncated": "version=1\nchecked_epoch=1\nrepo=1\n",
            "unsupported_version": base.replace("version=1", "version=2"),
            "nonnumeric_count": base.replace("repo=6", "repo=abc"),
            "invalid_flatpak_flag": base.replace(
                "flatpak_available=1", "flatpak_available=9"
            ),
            "missing_local_time": base.replace(
                "checked_local=" + time.strftime("%Y-%m-%d %H:%M", time.localtime(epoch)) + "\n",
                "",
            ),
            "missing_packages_end": base.replace("packages_end\n", ""),
        }
        for name, content in variants.items():
            with self.subTest(name=name):
                root = self.make_root()
                env, _, wb = setup_update_env(root, snapshot=False)
                (wb / "snapshot").write_text(content, encoding="utf-8")
                result = run_script(UPDATE, root, env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("No cached update list", result.stdout)
                self.assertNotIn("Repository updates", result.stdout)
                self.assertIn("not cached", result.stdout)

    def test_stale_snapshot_warns_but_remains_usable(self):
        root = self.make_root()
        old = int(time.time()) - 3 * 3600
        env, _, _ = setup_update_env(
            root,
            checked_epoch=old,
            packages=("[repo] pkg 1 -> 2",),
            counts=(1, 0, 0),
        )
        result = run_script(UPDATE, root, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("The cached list is", result.stdout)
        self.assertIn("Paru will refresh repositories", result.stdout)
        self.assertIn("Repository (1):", result.stdout)
        self.assertIn("pkg 1 -> 2", result.stdout)
        self.assertLess(
            result.stdout.index("The cached list is"),
            result.stdout.index("== Upgrade =="),
        )

    def test_dry_run_remains_live_and_never_uses_sudo(self):
        root = self.make_root()
        env, log, _ = setup_update_env(
            root, packages=("[repo] pkg 1 -> 2",), counts=(1, 0, 0)
        )
        result = run_script(UPDATE, root, env, "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = log.read_text(encoding="utf-8").splitlines()
        self.assertFalse(any(" sudo " in line for line in calls), calls)
        self.assertIn("Repository updates", result.stdout)
        self.assertRegex(result.stdout, r"Repository updates\s+3\b")
        self.assertIn("AUR updates", result.stdout)
        self.assertNotIn("Last checked", result.stdout)
        self.assertNotIn("(cached)", result.stdout)
        self.assertIn("DRY RUN", result.stdout)

    def test_readonly_paru_queries_do_not_block_update_flow(self):
        root = self.make_root()
        env, _, _ = setup_update_env(root, snapshot=False)
        make_stub(
            root / "bin",
            "pgrep",
            r'''case "$*" in
  *paru*) printf '1001 paru -Qum\n1002 paru -Qmq\n' ;;
  *) exit 1 ;;
esac''',
        )
        result = run_script(UPDATE, root, env, "--dry-run")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("No other updater is running", result.stdout)
        self.assertNotIn("Another updater is running", result.stdout + result.stderr)

        active_root = self.make_root()
        active_env, _, _ = setup_update_env(active_root, snapshot=False)
        make_stub(
            active_root / "bin",
            "pgrep",
            r'''case "$*" in
  *paru*) printf '1003 paru --pacman /usr/local/bin/pacman-filtered -Syu\n' ;;
  *) exit 1 ;;
esac''',
        )
        blocked = run_script(UPDATE, active_root, active_env, "--dry-run")
        self.assertEqual(blocked.returncode, 1)
        self.assertIn(
            "Another updater is running: 1003 paru", blocked.stderr
        )
        self.assertIn("Workflow aborted", blocked.stderr)

    def test_pacman_database_lock_blocks_upgrade(self):
        root = self.make_root()
        env, log, _ = setup_update_env(root, snapshot=False)
        lock = Path(env["PACMAN_DB_LOCK"])
        lock.write_text("", encoding="utf-8")
        result = run_script(UPDATE, root, env)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"Pacman database lock exists: {lock}", result.stderr)
        self.assertIn("Workflow aborted", result.stderr)
        self.assertFalse(log.exists() and log.read_text(encoding="utf-8").strip())

    def test_local_scenefx_helper_runs_after_upgrade(self):
        root = self.make_root()
        env, log, _ = setup_update_env(root, snapshot=False)
        helper = root / "update-scenefx"
        helper.write_text(
            '#!/usr/bin/env bash\n'
            'printf "%s helper %s\\n" "$(date +%s.%N)" "$*" >> "$CALLS"\n',
            encoding="utf-8",
        )
        helper.chmod(0o755)
        env["UPDATE_ALL_SCENEFX_HELPER"] = str(helper)
        result = run_script(UPDATE, root, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = log.read_text(encoding="utf-8").splitlines()
        helper_lines = [line for line in calls if " helper " in line]
        self.assertEqual(len(helper_lines), 1, calls)
        self.assertIn("--install", helper_lines[0])
        paru_upgrades = [
            line for line in calls
            if " paru " in line and "--pacman" in line and "-Syu" in line
        ]
        self.assertTrue(paru_upgrades, calls)
        self.assertGreaterEqual(
            float(helper_lines[0].split()[0]),
            float(paru_upgrades[0].split()[0]),
        )

    def test_check_updates_skips_during_pacman_lock(self):
        root = self.make_root()
        env, _, state = setup_check_env(root)
        lock = Path(env["PACMAN_DB_LOCK"])
        lock.write_text("", encoding="utf-8")
        result = run_script(CHECK, root, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertFalse((state / "waybar-updates" / "snapshot").exists())

    def test_check_updates_snapshot_notifications_and_failure_preservation(self):
        root = self.make_root()
        env, notify_log, state = setup_check_env(root)

        def notifications():
            return notify_log.read_text(encoding="utf-8") if notify_log.exists() else ""

        result = run_script(CHECK, root, env)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data["text"], "4")
        self.assertEqual(data["class"], "low")
        snapshot_path = state / "waybar-updates" / "snapshot"
        snap = snapshot_path.read_text(encoding="utf-8")
        for expected in (
            "version=1",
            "repo=2",
            "aur=1",
            "flatpak=1",
            "devel=2",
            "flatpak_available=1",
            "[repo] pkgA 1.0-1 -> 1.1-1",
            "[aur] aurPkg 1 -> 2",
            "[flatpak] org.example.App",
            "packages_end",
        ):
            self.assertIn(expected, snap)
        self.assertEqual(notifications(), "")

        time.sleep(1.1)
        result2 = run_script(CHECK, root, env)
        self.assertEqual(result2.returncode, 0, result2.stderr)
        snap2 = snapshot_path.read_text(encoding="utf-8")
        e1 = int(
            [line for line in snap.splitlines() if line.startswith("checked_epoch=")][0]
            .split("=", 1)[1]
        )
        e2 = int(
            [line for line in snap2.splitlines() if line.startswith("checked_epoch=")][0]
            .split("=", 1)[1]
        )
        self.assertGreaterEqual(e2, e1)
        self.assertEqual(notifications(), "")

        make_stub(
            root / "bin",
            "checkupdates",
            r"printf 'pkgA 1.0-1 -> 1.2-1\n'",
        )
        result3 = run_script(CHECK, root, env)
        self.assertEqual(result3.returncode, 0, result3.stderr)
        data3 = json.loads(result3.stdout)
        self.assertEqual(data3["text"], "3")
        notice = notifications()
        self.assertIn("Available updates changed: 3", notice)
        self.assertIn("Repository: 1", notice)
        snap3 = snapshot_path.read_text(encoding="utf-8")
        self.assertIn("repo=1", snap3)
        self.assertIn("[repo] pkgA 1.0-1 -> 1.2-1", snap3)

        make_stub(
            root / "bin",
            "checkupdates",
            r'echo "network down" >&2; exit 1',
        )
        result4 = run_script(CHECK, root, env)
        self.assertEqual(result4.returncode, 0, result4.stderr)
        data4 = json.loads(result4.stdout)
        self.assertEqual(data4["class"], "error")
        # AUR and Flatpak counts remain visible while the repository error is
        # reported in the tooltip; the previous snapshot stays untouched.
        self.assertEqual(data4["text"], "2")
        self.assertIn("network down", data4["tooltip"])
        self.assertEqual(snapshot_path.read_text(encoding="utf-8"), snap3)
        self.assertEqual(notifications(), notice)


if __name__ == "__main__":
    unittest.main()
