#!/usr/bin/env python3
"""Identify an App-authored version sync that needs no second build."""

import json
import os
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from urllib.parse import quote, urlencode
from urllib.request import Request, urlopen

REPO = "AetherKiri/Aether"
BOT_ID = 367451977
PREFIX = "automation/release-version-"
VERSION = re.compile(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}"
                     r"(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?")
FILES = {"apps/godot_app/project.godot", "apps/godot_app/export_presets.cfg"}
SHA = re.compile(r"[0-9a-f]{40}")


class Ineligible(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Ineligible(reason)


def identify(event, live):
    pr = event["pull_request"]
    for snapshot in (pr, live):
        require(snapshot["user"]["id"] == BOT_ID, "not the automation App")
        require(snapshot["head"]["repo"]["full_name"] == REPO
                and snapshot["base"]["repo"]["full_name"] == REPO
                and snapshot["base"]["ref"] == "main", "not a same-repository PR to main")

    head = pr["head"]["sha"]
    base = pr["base"]["sha"]
    branch = pr["head"]["ref"]
    require(live["state"] == "open" and live["head"]["sha"] == head
            and live["head"]["ref"] == branch, "PR head changed")
    version = branch.removeprefix(PREFIX)
    require(branch.startswith(PREFIX) and len(version) <= 128
            and VERSION.fullmatch(version), "not a release-version branch")
    require(SHA.fullmatch(base) and SHA.fullmatch(head), "invalid commit ID")
    require(1 <= live["changed_files"] <= len(FILES), "unexpected file count")
    return base, head, version


def build_number(run):
    number = run["run_number"]
    attempt = run["run_attempt"]
    require(type(number) is int and type(attempt) is int and number > 0 and attempt > 0,
            "invalid Release run metadata")
    return number * 100 + attempt


def api(path):
    request = Request(
        f"https://api.github.com/repos/{REPO}/{path}",
        headers={"Authorization": f"Bearer {os.environ['GH_TOKEN']}",
                 "Accept": "application/vnd.github+json"},
    )
    with urlopen(request, timeout=10) as response:
        return json.load(response)


def git(*args):
    return subprocess.check_output(["git", *args], timeout=25)


def release_candidates(version):
    # publish creates the Release before update-version opens the PR, but the
    # Release workflow itself may still be finishing when the PR first starts.
    for retry in range(7):
        pending = False
        candidates = []
        for tag in (version, f"v{version}"):
            refs = dict(line.split()[::-1] for line in git(
                "ls-remote", "--tags", "origin", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}"
            ).decode().splitlines())
            sha = refs.get(f"refs/tags/{tag}^{{}}", refs.get(f"refs/tags/{tag}"))
            if sha is None or not SHA.fullmatch(sha):
                continue
            query = urlencode({"branch": tag, "event": "push", "head_sha": sha, "per_page": 20})
            runs = api(f"actions/workflows/release.yml/runs?{query}")
            require(runs["total_count"] <= 20, "ambiguous Release history")
            for run in runs["workflow_runs"]:
                if (run["event"] != "push" or run["head_branch"] != tag
                        or run["head_sha"] != sha
                        or run["path"].split("@")[0] != ".github/workflows/release.yml"):
                    continue
                if run["status"] != "completed":
                    pending = True
                elif run["conclusion"] == "success":
                    release = api(f"releases/tags/{quote(tag, safe='')}")
                    require(release["tag_name"] == tag and not release["draft"]
                            and release["published_at"], "Release was not published")
                    candidates.append((tag, run))
        if candidates or not pending or retry == 6:
            return candidates
        time.sleep(10)


def verify_changes(base, head, merge, changed_paths, candidates, setter):
    require(set(git("diff", "--no-renames", "--name-only", "-z", base, merge)
                .decode().rstrip("\0").split("\0")) == changed_paths,
            "unexpected files in the proposed merge")
    original, updated = {}, {}
    for path in sorted(FILES):
        for rev in (base, head, merge):
            require(git("ls-tree", rev, "--", path).startswith(b"100644 blob "),
                    "version metadata is not a regular file with unchanged mode")
        original[path] = git("show", f"{base}:{path}")
        updated[path] = git("show", f"{merge}:{path}")
        require(git("show", f"{head}:{path}") == updated[path],
                "PR head and proposed merge metadata differ")

    for tag, run in candidates:
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            for path, content in original.items():
                dest = root / path
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(content)
            subprocess.run([sys.executable, "-I", str(setter), tag,
                            "--build-number", str(build_number(run)),
                            "--project-root", str(root)], check=True, timeout=10,
                           stdout=subprocess.DEVNULL)
            if all((root / path).read_bytes() == updated[path] for path in FILES):
                return run["id"]
    raise Ineligible("merge does not match metadata generated from a successful Release")


def main():
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    number = event["number"]
    require(type(number) is int and number > 0, "invalid PR number")
    pr = api(f"pulls/{number}")
    base, head, version = identify(event, pr)
    files = api(f"pulls/{number}/files?per_page=10")
    changed_paths = {row["filename"] for row in files}
    require(len(files) == len(changed_paths) == pr["changed_files"]
            and changed_paths <= FILES and all(row["status"] == "modified" for row in files),
            "PR changes more than version metadata")
    merge = os.environ["GITHUB_SHA"]
    require(SHA.fullmatch(merge) and git("rev-parse", "HEAD").decode().strip() == base,
            "missing trusted base checkout")
    git("fetch", "--no-tags", "--depth=2", "origin", merge)
    require(git("rev-list", "--parents", "-n", "1", merge).decode().split()
            == [merge, base, head], "merge commit does not match PR snapshot")
    candidates = release_candidates(version)
    require(candidates, "no successful published Release for this version")
    run_id = verify_changes(base, head, merge, changed_paths, candidates,
                            Path(".github/scripts/set-release-version.py").resolve())
    require(api(f"pulls/{number}")["head"]["sha"] == head, "PR head changed during verification")
    print(f"Release run {run_id} already built this version. Skipping the duplicate PR build.")
    with Path(os.environ["GITHUB_OUTPUT"]).open("a", encoding="utf-8") as output:
        output.write("skip_build=true\n")


if __name__ == "__main__":
    try:
        main()
    except Ineligible as error:
        print(f"Use ordinary CI: {error}")
    except Exception as error:
        print(f"Use ordinary CI: verification unavailable ({type(error).__name__})")
