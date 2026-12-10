#!/usr/bin/env python3
"""Retry only diagnosed infrastructure failures on trusted Aether CI runs."""

import json
import os
from pathlib import Path
import re
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen

REPO = "AetherKiri/Aether"
WORKFLOWS = {
    ".github/workflows/build-android.yml",
    ".github/workflows/build-ios.yml",
    ".github/workflows/build-macos.yml",
    ".github/workflows/build-linux.yml",
    ".github/workflows/flutter-host.yml",
}
FAILURES = {"failure", "startup_failure", "timed_out"}
MAX_ATTEMPT = 3  # Initial attempt + at most two reruns (including manual reruns).
NOT_ACQUIRED = "The job was not acquired by Runner of type hosted even after multiple attempts"
LOST_RUNNER = "The hosted runner lost communication with the server"
LOST_SUFFIX = (
    "Anything in your workflow that terminates the runner process, starves it for CPU/Memory, "
    "or blocks its network access can cause this error."
)
GITHUB_NO_SERVER = (
    "No server is currently available to service your request. Sorry about that. "
    "Please try resubmitting your request and contact us if the problem persists."
)
PUBLIC_CHECKOUT = "Check out the public vcpkg registry"


class API:
    def __init__(self, token):
        self.token = token

    def request(self, endpoint, method="GET"):
        # Never follow a URL supplied by the triggering event or job output.
        req = Request(
            f"https://api.github.com/repos/{REPO}/{endpoint}",
            headers={
                "Authorization": f"Bearer {self.token}",
                "Accept": "application/vnd.github+json",
                "X-GitHub-Api-Version": "2026-03-10",
            },
            method=method,
        )
        with urlopen(req, timeout=25) as response:
            if method == "POST":
                if response.status != 201:
                    raise RuntimeError(f"Unexpected rerun API status {response.status}")
                return None
            return json.load(response)

    def pages(self, endpoint, key=None):
        # GitHub caps annotations per check and the monitored workflows have
        # very few jobs. Fail closed on unsupported/truncated data.
        for page in range(1, 21):
            payload = self.request(f"{endpoint}?per_page=100&page={page}")
            items = payload[key] if key else payload
            yield from items
            if len(items) < 100:
                return
        raise RuntimeError("API pagination limit reached")


def eligible(run, repo_id):
    return (
        run.get("path") in WORKFLOWS
        and (run.get("head_repository") or {}).get("id") == repo_id
        and (
            run.get("event") == "pull_request"
            or (run.get("event") in {"push", "workflow_dispatch"} and run.get("head_branch") == "main")
        )
    )


def system_messages(annotations):
    for a in annotations:
        # Match the server/global annotation shape seen in real runs. PRs from
        # a different repository are excluded; do not trust arbitrary logs.
        if (
            a.get("path") == ".github"
            and a.get("start_line") == a.get("end_line") == 1
            and a.get("annotation_level") == "failure"
            and not a.get("title")
            and not a.get("raw_details")
            and isinstance(a.get("message"), str)
        ):
            yield a["message"].strip()


def classify(job, annotations):
    if job.get("status") != "completed" or job.get("conclusion") not in FAILURES:
        return None
    steps = job.get("steps") or []
    messages = set(system_messages(annotations))
    if messages & {NOT_ACQUIRED, NOT_ACQUIRED + "."} and not steps and not job.get("runner_id"):
        return "hosted runner did not acquire job"
    failures = {step["name"] for step in steps if step.get("conclusion") == "failure"}
    if messages & {LOST_RUNNER, LOST_RUNNER + ".", f"{LOST_RUNNER}. {LOST_SUFFIX}"} and not failures:
        return "hosted runner lost communication"
    if failures == {PUBLIC_CHECKOUT} and GITHUB_NO_SERVER in messages:
        return "GitHub unavailable during public vcpkg checkout"
    return None


def same_attempt(a, b, repo_id):
    return (
        all(a.get(k) == b.get(k) for k in ("id", "run_attempt", "head_sha", "status", "conclusion"))
        and eligible(a, repo_id)
        and eligible(b, repo_id)
    )


def observe_next(api, run_path, previous, wait_seconds, sleep, now, report):
    # Do not rely on whether a GITHUB_TOKEN job rerun generates another
    # workflow_run delivery. The original observer polls the same run ID.
    deadline = now() + wait_seconds
    accepted = False
    while now() < deadline:
        try:
            current = api.request(run_path)
        except (OSError, ValueError) as exc:
            report(f"Poll failed ({type(exc).__name__}); retrying the read only.")
        else:
            attempt = current["run_attempt"]
            if attempt > previous + 1:
                report("A newer attempt already exists; no further automatic rerun.")
                return None
            if attempt == previous + 1:
                if not accepted:
                    report(f"GitHub started attempt {attempt} for the same run.")
                    accepted = True
                if current["status"] == "completed":
                    return current
        sleep(min(60, max(0, deadline - now())))
    report("Timed out observing the rerun. No further retry was submitted.")
    return None


def retry(api, event, *, wait_seconds=8400, sleep=time.sleep, now=time.monotonic, report=print):
    observed = event["workflow_run"]
    repository = event["repository"]
    run_id = observed.get("id")
    if (
        repository.get("full_name") != REPO
        or not isinstance(run_id, int)
        or run_id <= 0
        or not eligible(observed, repository["id"])
    ):
        report("Skip: workflow, event, or head repository not allowed.")
        return
    repo_id = repository["id"]
    run_path = f"actions/runs/{run_id}"
    current = api.request(run_path)
    if not same_attempt(observed, current, repo_id):
        report("Skip: stale event or source run no longer eligible.")
        return

    while current:
        attempt = current["run_attempt"]
        if (
            not eligible(current, repo_id)
            or current["status"] != "completed"
            or current["conclusion"] not in FAILURES
            or not 1 <= attempt < MAX_ATTEMPT
        ):
            report(f"Stop: attempt {attempt}, status={current['status']}, conclusion={current['conclusion']}.")
            return
        jobs = list(api.pages(f"{run_path}/attempts/{attempt}/jobs", "jobs"))
        for job in jobs:
            job_id = job.get("id")
            match = re.fullmatch(
                rf"https://api\.github\.com/repos/{re.escape(REPO)}/check-runs/([1-9][0-9]*)",
                job.get("check_run_url") or "",
                re.IGNORECASE,
            )
            if (
                not isinstance(job_id, int) or job_id <= 0 or not match
                or job.get("status") != "completed" or job.get("conclusion") not in FAILURES
            ):
                continue
            annotations = list(api.pages(f"check-runs/{match[1]}/annotations"))
            reason = classify(job, annotations)
            if not reason:
                report(f"Run {run_id} attempt {attempt}: job {job_id} has no eligible infrastructure failure.")
                continue
            # Recheck after listing annotations; a human or another event may
            # have started a newer attempt. Do not replay a failed or ambiguous POST.
            if not same_attempt(current, api.request(run_path), repo_id):
                report("Skip: another attempt started before the rerun request.")
                return
            try:
                api.request(f"actions/jobs/{job_id}/rerun", method="POST")
            except HTTPError as exc:
                report(f"Rerun was not accepted (HTTP {exc.code}); not resubmitting.")
                return
            except OSError:
                report("Rerun response was ambiguous; observing without resubmitting.")
            else:
                report(f"Run {run_id} attempt {attempt}: reran job {job_id} ({reason}).")
            if attempt == MAX_ATTEMPT - 1:
                report("Retry budget reached; the last job will complete independently.")
                return
            current = observe_next(api, run_path, attempt, wait_seconds, sleep, now, report)
            break
        else:
            report(f"Run {run_id} attempt {attempt}: no eligible failed job.")
            return


if __name__ == "__main__":
    def report(line):
        print(line, flush=True)
        if os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as summary:
                summary.write(f"- {line}\n")

    retry(API(os.environ["GH_TOKEN"]), json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()), report=report)
