import os
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]
HELPER = REPO / "home/.local/bin/update-scenefx"


def write_stub(bindir, name, body):
    path = bindir / name
    path.write_text("#!/usr/bin/env bash\n" + body + "\n", encoding="utf-8")
    path.chmod(0o755)


class UpdateScenefxTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.build = self.root / "build"
        self.build.mkdir()
        (self.build / "PKGBUILD").write_text(
            "pkgname=scenefx-git\n"
            "pkgver=r351.063c499\n"
            "pkgrel=1\n"
            'provides=("libscenefx-0.5.so")\n'
            "conflicts=('scenefx')\n"
            'source=("scenefx::git+https://github.com/wlrfx/scenefx.git")\n',
            encoding="utf-8",
        )
        self.bindir = self.root / "bin"
        self.bindir.mkdir()
        self.state = self.root / "state"
        self.state.mkdir()
        (self.state / "version").write_text("r351.063c499-1\n", encoding="utf-8")
        (self.state / "soname").write_text("libscenefx-0.5.so\n", encoding="utf-8")
        self.make_log = self.root / "makepkg.log"
        self.pacman_log = self.root / "pacman.log"
        self.paru_log = self.root / "paru.log"
        self.build_log = self.root / "build.log"
        self.upstream = "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
        self.build_version = "r352.abcdef1-1"
        self.build_soname = "libscenefx-0.5.so"
        self.env = dict(
            os.environ,
            PATH=f"{self.bindir}:/usr/bin:/bin",
            SCENEFX_BUILD_DIR=str(self.build),
            SCENEFX_GIT=str(self.bindir / "git"),
            SCENEFX_PACMAN=str(self.bindir / "pacman"),
            SCENEFX_MAKEPKG=str(self.bindir / "makepkg"),
            SCENEFX_PARU=str(self.bindir / "paru"),
            SCENEFX_TAR=str(self.bindir / "tar"),
            SCENEFX_SUDO="",
            STATE_VERSION=str(self.state / "version"),
            STATE_SONAME=str(self.state / "soname"),
            BUILT_VERSION=str(self.state / "built_version"),
            BUILT_SONAME=str(self.state / "built_soname"),
            UPSTREAM_SHA=self.upstream,
            BUILD_VERSION=self.build_version,
            BUILD_SONAME=self.build_soname,
            MAKEPKG_LOG=str(self.make_log),
            PACMAN_LOG=str(self.pacman_log),
            PARU_LOG=str(self.paru_log),
            BUILD_LOG=str(self.build_log),
        )
        write_stub(self.bindir, "git", 'printf "%s\\tHEAD\\n" "$UPSTREAM_SHA"')
        write_stub(
            self.bindir,
            "pacman",
            r'''printf '%s\n' "$*" >> "$PACMAN_LOG"
case "$1" in
  -Q)
    printf 'scenefx-git %s\n' "$(cat "$STATE_VERSION")"
    ;;
  -Qi)
    printf 'Name            : scenefx-git\nProvides        : %s=0-64\n' "$(cat "$STATE_SONAME")"
    ;;
  -Ql)
    printf 'scenefx-git /usr/lib/%s\n' "$(cat "$STATE_SONAME")"
    ;;
  -U)
    for arg in "$@"; do package=$arg; done
    printf 'installed %s\n' "$package" >> "$BUILD_LOG"
    cp -- "$BUILT_VERSION" "$STATE_VERSION"
    cp -- "$BUILT_SONAME" "$STATE_SONAME"
    ;;
  *) exit 0 ;;
esac''',
        )
        write_stub(
            self.bindir,
            "makepkg",
            r'''printf '%s\n' "$*" >> "$MAKEPKG_LOG"
if [[ " $* " == *" --cleanbuild "* ]]; then
  [[ ${FAIL_BUILD:-0} == 1 ]] && exit 1
  printf '%s' "$BUILD_VERSION" > "$BUILT_VERSION"
  printf '%s' "$BUILD_SONAME" > "$BUILT_SONAME"
else
  [[ -f $BUILT_VERSION ]] || exit 1
fi
package="$PWD/scenefx-git-$(cat "$BUILT_VERSION")-x86_64.pkg.tar.zst"
: > "$package"
''',
        )
        write_stub(
            self.bindir,
            "tar",
            'printf "usr/lib/\\nusr/lib/%s\\n" "$(cat "$BUILT_SONAME")"',
        )
        write_stub(
            self.bindir,
            "paru",
            r'''printf '%s\n' "$*" >> "$PARU_LOG"
exit 0''',
        )

    def run_helper(self, *args):
        return subprocess.run(
            ["bash", str(HELPER), *args],
            env=self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )

    def test_up_to_date_skips_build(self):
        self.env["UPSTREAM_SHA"] = "063c499" + "0" * 33
        result = self.run_helper("--install")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("is up to date", result.stdout)
        self.assertFalse(self.make_log.exists())

    def test_check_mode_reports_update_without_building(self):
        result = self.run_helper("--check")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("update available", result.stdout)
        self.assertIn("deadbee", result.stdout)
        self.assertFalse(self.make_log.exists())

    def test_same_soname_builds_installs_without_swayfx_rebuild(self):
        result = self.run_helper("--install")
        self.assertEqual(result.returncode, 0, result.stderr)
        makepkg_calls = self.make_log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(makepkg_calls), 1)
        self.assertIn("--cleanbuild", makepkg_calls[0])
        pacman_calls = self.pacman_log.read_text(encoding="utf-8").splitlines()
        self.assertTrue(any(line.startswith("-U ") for line in pacman_calls), pacman_calls)
        self.assertFalse(self.paru_log.exists())
        self.assertIn(
            'provides=("libscenefx-0.5.so")',
            (self.build / "PKGBUILD").read_text(encoding="utf-8"),
        )

    def test_soname_change_updates_pkgbuild_and_rebuilds_swayfx(self):
        self.build_soname = "libscenefx-0.6.so"
        self.env["BUILD_SONAME"] = self.build_soname
        result = self.run_helper("--install")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("SONAME changed", result.stdout)
        self.assertIn(
            'provides=("libscenefx-0.6.so")',
            (self.build / "PKGBUILD").read_text(encoding="utf-8"),
        )
        makepkg_calls = self.make_log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(len(makepkg_calls), 2)
        self.assertIn("--cleanbuild", makepkg_calls[0])
        self.assertNotIn("--cleanbuild", makepkg_calls[1])
        paru_calls = self.paru_log.read_text(encoding="utf-8").splitlines()
        self.assertEqual(
            paru_calls,
            ["-S --rebuild --noconfirm --skipreview swayfx-git"],
        )

    def test_build_failure_does_not_install_or_rebuild(self):
        self.env["FAIL_BUILD"] = "1"
        result = self.run_helper("--install")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("makepkg failed", result.stderr)
        self.assertEqual(
            len(self.make_log.read_text(encoding="utf-8").splitlines()), 1
        )
        pacman_calls = self.pacman_log.read_text(encoding="utf-8").splitlines()
        self.assertFalse(any(line.startswith("-U ") for line in pacman_calls), pacman_calls)
        self.assertFalse(self.paru_log.exists())

    def test_missing_pkgbuild_fails(self):
        self.env["SCENEFX_BUILD_DIR"] = str(self.root / "missing")
        result = self.run_helper("--install")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing", result.stderr)


if __name__ == "__main__":
    unittest.main()
