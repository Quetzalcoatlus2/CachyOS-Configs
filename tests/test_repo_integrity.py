import json
import re
import subprocess
import tomllib
import unittest
from pathlib import Path

try:
    import yaml
except ImportError:  # pragma: no cover - exercised only in minimal environments
    yaml = None


REPO = Path(__file__).resolve().parents[1]


def tracked_files():
    return subprocess.check_output(
        ["git", "-C", str(REPO), "ls-files", "-z"], text=True
    ).split("\0")


def load_jsonc(path):
    text = path.read_text(encoding="utf-8")
    # Strip comments and trailing commas while preserving string contents.
    text = re.sub(
        r'("(?:\\.|[^"\\])*")|//[^\n]*|/\*.*?\*/',
        lambda match: match.group(1) or "",
        text,
        flags=re.S,
    )
    text = re.sub(
        r'("(?:\\.|[^"\\])*")|,\s*(?=[}\]])',
        lambda match: match.group(1) or "",
        text,
    )
    return json.loads(text)


class RepositoryIntegrityTests(unittest.TestCase):
    def test_git_tracks_expected_files(self):
        files = set(tracked_files())
        for expected in (
            ".github/workflows/check.yml",
            ".github/dependabot.yml",
            ".githooks/pre-commit",
            "sync.sh",
            "home/.zshrc",
            "ubuntu-thinkpad/.zshrc",
        ):
            self.assertIn(expected, files)

    @unittest.skipIf(yaml is None, "PyYAML is not installed")
    def test_workflow_yaml_parses_and_has_quality_gate_steps(self):
        workflow_path = REPO / ".github/workflows/check.yml"
        with workflow_path.open(encoding="utf-8") as handle:
            workflow = yaml.safe_load(handle)
        self.assertIn("jobs", workflow)
        self.assertIn("check", workflow["jobs"])
        job = workflow["jobs"]["check"]
        self.assertEqual(workflow.get("permissions"), {"contents": "read"})
        self.assertIn("timeout-minutes", job)
        # mapfile/process substitution require bash even inside a container job.
        self.assertEqual(job.get("defaults", {}).get("run", {}).get("shell"), "bash")
        steps = job["steps"]
        names = {step.get("name") for step in steps if isinstance(step, dict)}
        self.assertTrue({
            "Repository validation (no live host)",
            "ShellCheck",
            "Actionlint",
            "Zsh syntax",
            "Pyflakes",
            "Unit tests",
            "Clang toolchain smoke test",
        }.issubset(names))
        install = next(
            step["run"] for step in steps
            if step.get("name") == "Install validation tools"
        )
        for tool in ("actionlint", "clang", "python-yaml", "shellcheck", "python-pyflakes"):
            self.assertIn(tool, install)
        shellcheck = next(
            step["run"] for step in steps
            if step.get("name") == "ShellCheck"
        )
        self.assertNotIn("find . -name '*.sh'", shellcheck)
        self.assertIn("bash", shellcheck)
        pyflakes_step = next(
            step["run"] for step in steps
            if step.get("name") == "Pyflakes"
        )
        self.assertIn("*.py", pyflakes_step)
        self.assertIn("python", pyflakes_step)
        unit_step = next(
            step["run"] for step in steps
            if step.get("name") == "Unit tests"
        )
        self.assertIn("**/test_*.py", unit_step)
        self.assertNotIn("discover -s tests", unit_step)
        self.assertIn("shellcheck", shellcheck)

        dependabot_path = REPO / ".github/dependabot.yml"
        with dependabot_path.open(encoding="utf-8") as handle:
            dependabot = yaml.safe_load(handle)
        self.assertEqual(dependabot.get("version"), 2)
        ecosystems = {update["package-ecosystem"] for update in dependabot["updates"]}
        self.assertIn("github-actions", ecosystems)

    @unittest.skipIf(yaml is None, "PyYAML is not installed")
    def test_all_workflows_share_baseline_guards(self):
        workflow_dir = REPO / ".github/workflows"
        workflows = sorted(workflow_dir.glob("*.yml")) + sorted(workflow_dir.glob("*.yaml"))
        self.assertTrue(workflows)
        for path in workflows:
            with path.open(encoding="utf-8") as handle:
                workflow = yaml.safe_load(handle)
            jobs = workflow.get("jobs") or {}
            self.assertTrue(jobs, path.name)
            for job in jobs.values():
                self.assertIn("timeout-minutes", job, path.name)
                self.assertIn("concurrency", workflow, path.name)
            self.assertEqual(workflow.get("permissions"), {"contents": "read"}, path.name)

    def test_all_json_jsonc_toml_and_yaml_configs_parse(self):
        for rel in tracked_files():
            if not rel:
                continue
            path = REPO / rel
            if not path.is_file():
                continue
            suffix = path.suffix
            try:
                if suffix == ".json":
                    json.loads(path.read_text(encoding="utf-8"))
                elif suffix == ".jsonc":
                    load_jsonc(path)
                elif suffix == ".toml":
                    tomllib.loads(path.read_text(encoding="utf-8"))
                elif suffix in (".yml", ".yaml"):
                    if yaml is not None:
                        with path.open(encoding="utf-8") as handle:
                            yaml.safe_load(handle)
            except Exception as exc:
                self.fail(f"{rel} failed to parse: {exc}")

    def test_shared_calendar_and_cli_aliases(self):
        cachyos_calendar = (REPO / "home/.config/waybar/scripts/calendar-belgium.py").read_bytes()
        ubuntu_calendar = (REPO / "ubuntu-thinkpad/.config/waybar/scripts/calendar-belgium.py").read_bytes()
        self.assertEqual(cachyos_calendar, ubuntu_calendar)
        for rel in ("home/.zshrc", "ubuntu-thinkpad/.zshrc"):
            text = (REPO / rel).read_text(encoding="utf-8")
            self.assertIn("alias top='btop'", text, rel)
            self.assertIn("alias df='duf'", text, rel)

    def test_required_files_are_executable(self):
        for rel in (".githooks/pre-commit", "sync.sh"):
            mode = (REPO / rel).stat().st_mode
            self.assertTrue(mode & 0o111, rel)

    def test_every_tracked_sh_file_has_a_shell_shebang(self):
        for rel in tracked_files():
            if not rel.endswith(".sh"):
                continue
            first = (REPO / rel).read_text(encoding="utf-8", errors="replace").splitlines()[0]
            self.assertRegex(
                first,
                r"^#!.*(/sh|/bash|env sh|env bash)(\s|$)",
                f"{rel} would be skipped by the shebang-based ShellCheck gate",
            )


if __name__ == "__main__":
    unittest.main()
