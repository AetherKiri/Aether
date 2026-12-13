"""Exercise the fast path and its refusal cases without GitHub credentials."""

import copy
import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / ".github/scripts"
SETTER = SCRIPTS / "set-release-version.py"
SPEC = importlib.util.spec_from_file_location("gate", SCRIPTS / "verify-release-version-pr.py")
gate = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(gate)
TAG = "1.2.6-alpha.1"
RUN = {"id": 123, "run_number": 99, "run_attempt": 1, "event": "push",
       "head_branch": TAG, "head_sha": "c" * 40,
       "path": ".github/workflows/release.yml", "status": "completed",
       "conclusion": "success"}


def pr_snapshot(base="a" * 40, head="b" * 40):
    return {"user": {"id": gate.BOT_ID}, "state": "open", "changed_files": 2,
            "head": {"repo": {"full_name": gate.REPO},
                     "ref": gate.PREFIX + TAG, "sha": head},
            "base": {"repo": {"full_name": gate.REPO}, "ref": "main", "sha": base}}


class GateTests(unittest.TestCase):
    def test_identity_requires_app_same_repo_main_version_branch_and_current_head(self):
        pr = pr_snapshot()
        self.assertEqual(gate.identify({"pull_request": pr}, copy.deepcopy(pr))[2], TAG)
        changes = [
            ("user", "id", 1),
            ("head", "repo", {"full_name": "other/Aether"}),
            ("base", "ref", "test"),
            ("head", "ref", "submodule-update/main"),
            ("head", "sha", "d" * 40),
        ]
        for key, field, value in changes:
            with self.subTest(key=key, field=field):
                live = copy.deepcopy(pr)
                live[key][field] = value
                with self.assertRaises(gate.Ineligible):
                    gate.identify({"pull_request": pr}, live)

    def test_release_lookup_waits_and_requires_publish_and_exact_tag_sha(self):
        tag_line = f"{RUN['head_sha']}\trefs/tags/{TAG}\n".encode()
        cases = [
            ("pending", {"status": "in_progress"}, 2, True),
            ("failed", {"conclusion": "failure"}, 1, False),
            ("wrong SHA", {"head_sha": "d" * 40}, 1, False),
        ]
        for name, modifications, attempts, accepted in cases:
            with self.subTest(name=name):
                count = 0

                def api(path):
                    nonlocal count
                    if path.startswith("actions/"):
                        count += 1
                        row = RUN | modifications if count == 1 else RUN
                        return {"total_count": 1, "workflow_runs": [row]}
                    return {"tag_name": TAG, "draft": False, "published_at": "2026-12-12"}

                with patch.object(gate, "git", side_effect=lambda *a: tag_line if a[3].endswith("/" + TAG) else b""), \
                     patch.object(gate, "api", side_effect=api), patch.object(gate.time, "sleep"):
                    self.assertEqual(bool(gate.release_candidates(TAG)), accepted)
                    self.assertEqual(count, attempts)

    def test_full_gate_uses_exact_merge_bytes_and_falls_back_on_uncertainty(self):
        with tempfile.TemporaryDirectory() as temp:
            self.exercise_worktree(Path(temp))

    def exercise_worktree(self, temp):
        repo = temp / "repo"
        origin = temp / "origin"
        subprocess.run(["git", "init", "-q", "-b", "main", str(origin)], check=True)

        def git(*args):
            return subprocess.check_output(["git", "-C", str(origin), *args]).decode().strip()

        for key, value in (("user.name", "Aether test"), ("user.email", "test@example.invalid")):
            git("config", key, value)
        (origin / ".github/scripts").mkdir(parents=True)
        (origin / ".github/scripts/set-release-version.py").write_bytes(SETTER.read_bytes())
        for name in gate.FILES:
            file = origin / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes((ROOT / name).read_bytes())
        # Ensure the fixture starts with a different version and build number.
        for version, build in [("1.2.5", "9801"), (TAG, "9901")]:
            subprocess.run([sys.executable, str(SETTER), version, "--build-number", build,
                            "--project-root", str(origin)], check=True, stdout=subprocess.DEVNULL)
            git("add", ".")
            git("commit", "-qm", version)
            if build == "9801":
                base = git("rev-parse", "HEAD")
                git("switch", "-qc", gate.PREFIX + TAG)
        head = git("rev-parse", "HEAD")
        git("switch", "-q", "main")
        git("merge", "-q", "--no-ff", head, "-m", "proposed merge")
        merge = git("rev-parse", "HEAD")
        subprocess.run(["git", "clone", "-q", "--branch", "main",
                        f"file://{origin}", str(repo)], check=True)
        subprocess.run(["git", "-C", str(repo), "checkout", "-q", base], check=True)

        event = temp / "event.json"
        snapshot = pr_snapshot(base, head)
        event.write_text(json.dumps({"number": 1, "pull_request": snapshot}))
        output = temp / "output"
        files = [{"filename": name, "status": "modified"} for name in sorted(gate.FILES)]

        def api(path):
            return files if "/files" in path else snapshot

        cwd = Path.cwd()
        try:
            os.chdir(repo)
            with patch.dict(os.environ, {"GITHUB_EVENT_PATH": str(event),
                                        "GITHUB_OUTPUT": str(output), "GITHUB_SHA": merge}), \
                 patch.object(gate, "api", side_effect=api), \
                 patch.object(gate, "release_candidates", return_value=[(TAG, RUN)]) as release:
                gate.main()
                self.assertEqual(output.read_text(), "skip_build=true\n")
                output.unlink()
                release.return_value = [(TAG, RUN | {"run_attempt": 2})]
                with self.assertRaisesRegex(gate.Ineligible, "does not match"):
                    gate.main()
                self.assertFalse(output.exists())

                files[0]["filename"] = ".github/workflows/build-ios.yml"
                with self.assertRaisesRegex(gate.Ineligible, "more than version metadata"):
                    gate.main()
                self.assertFalse(output.exists())
        finally:
            os.chdir(cwd)


if __name__ == "__main__":
    unittest.main()
