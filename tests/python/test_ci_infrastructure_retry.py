import importlib.util
from pathlib import Path
import unittest
from urllib.error import HTTPError

spec = importlib.util.spec_from_file_location(
    "infra_retry", Path(__file__).resolve().parents[2] / ".github/scripts/retry-ci-infrastructure.py"
)
infra = importlib.util.module_from_spec(spec)
spec.loader.exec_module(infra)


def job(index=11, failed_steps=(), **changes):
    return {
        "id": index,
        "status": "completed",
        "conclusion": "failure",
        "runner_id": 0,
        "steps": [{"name": s, "conclusion": "failure"} for s in failed_steps],
        "check_run_url": f"https://api.github.com/repos/{infra.REPO}/check-runs/{index}",
        **changes,
    }


def annotation(message=infra.NOT_ACQUIRED, **changes):
    return {
        "message": message, "path": ".github", "annotation_level": "failure",
        "start_line": 1, "end_line": 1, "title": "", "raw_details": "", **changes,
    }


def run(attempt=1, **changes):
    return {
        "id": 42, "run_attempt": attempt, "head_sha": "abc",
        "status": "completed", "conclusion": "failure",
        "event": "pull_request", "head_repository": {"id": 7},
        "path": ".github/workflows/build-macos.yml", **changes,
    }


class ClassifierTests(unittest.TestCase):
    def test_unacquired_runner_needs_no_steps_or_runner(self):
        a = [annotation()]
        self.assertTrue(infra.classify(job(), a))
        self.assertFalse(infra.classify(job(runner_id=3), a))
        self.assertFalse(infra.classify(job(steps=[{"name": "Build", "conclusion": "success"}]), a))

    def test_lost_runner_requires_no_reported_build_failure(self):
        a = [annotation(infra.LOST_RUNNER + ". " + infra.LOST_SUFFIX)]
        self.assertTrue(infra.classify(job(runner_id=3, steps=[{"name": "Build", "conclusion": None}]), a))
        self.assertFalse(infra.classify(job(failed_steps=["Build Android Release"]), a))

    def test_actual_aether_checkout_unavailability_signature(self):
        a = [annotation(infra.GITHUB_NO_SERVER)]
        self.assertTrue(infra.classify(job(failed_steps=[infra.PUBLIC_CHECKOUT]), a))
        self.assertFalse(infra.classify(job(failed_steps=["Build iOS Debug"]), a))
        self.assertFalse(infra.classify(job(failed_steps=[infra.PUBLIC_CHECKOUT, "Test"]), a))

    def test_application_failures_and_arbitrary_http_are_not_infrastructure(self):
        for message in ("HTTP 429", "HTTP 503", "HTTP 618", "Exit code 1", "Runner failed",
                        "compiler printed: " + infra.NOT_ACQUIRED):
            with self.subTest(message=message):
                self.assertIsNone(infra.classify(job(failed_steps=["Build"]), [annotation(message)]))
        self.assertIsNone(infra.classify(job(conclusion="timed_out"), []))
        self.assertIsNone(infra.classify(job(conclusion="cancelled"), [annotation()]))
        self.assertIsNone(infra.classify(job(), [annotation(path="test/file")]))
        self.assertIsNone(infra.classify(job(), [annotation(title="custom command")]))

    def test_head_and_event_policy(self):
        self.assertTrue(infra.eligible(run(), 7))
        self.assertTrue(infra.eligible(run(event="push", head_branch="main"), 7))
        self.assertFalse(infra.eligible(run(head_repository={"id": 8}), 7))
        self.assertFalse(infra.eligible(run(event="push", head_branch="v1.2.3"), 7))
        self.assertFalse(infra.eligible(run(path=".github/workflows/release.yml"), 7))


class FakeAPI:
    def __init__(self, observations, attempts, errors=None):
        self.observations = iter(observations)
        self.attempts = attempts
        self.posts = []
        self.errors = errors or {}

    def request(self, endpoint, method="GET"):
        if method == "GET":
            assert endpoint == "actions/runs/42", endpoint
            return next(self.observations)
        self.posts.append(endpoint)
        if endpoint in self.errors:
            raise self.errors[endpoint]

    def pages(self, endpoint, key=None):
        if key == "jobs":
            attempt = int(endpoint.split("/")[-2])
            return iter([j for j, _ in self.attempts[attempt]])
        check = int(endpoint.split("/")[1])
        return iter(next(annotations for batch in self.attempts.values() for j, annotations in batch if j["id"] == check))


class ControllerTests(unittest.TestCase):
    def execute(self, api, observed=None):
        timestamp = [0]
        report = []
        def sleep(delay):
            timestamp[0] += delay
        infra.retry(
            api,
            {"workflow_run": observed or run(), "repository": {"full_name": infra.REPO, "id": 7}},
            report=report.append, wait_seconds=180, sleep=sleep, now=lambda: timestamp[0],
        )
        return report

    def test_two_job_only_retries_without_a_second_event(self):
        api = FakeAPI([run(), run(), run(2, status="in_progress", conclusion=None), run(2), run(2)],
                      {1: [(job(11), [annotation()])], 2: [(job(22), [annotation()])]})
        self.assertIn("GitHub started attempt 2 for the same run.", self.execute(api))
        self.assertEqual(api.posts, ["actions/jobs/11/rerun", "actions/jobs/22/rerun"])

    def test_first_rerun_success_stops(self):
        api = FakeAPI([run(), run(), run(2, conclusion="success")], {1: [(job(), [annotation()])]})
        self.execute(api)
        self.assertEqual(len(api.posts), 1)

    def test_never_reruns_normal_failure_in_mixed_run(self):
        api = FakeAPI([run(), run(), run(2)],
                      {1: [(job(9, failed_steps=["Compile"]), [annotation()]), (job(11), [annotation()])],
                       2: [(job(22, failed_steps=["Tests"]), [annotation("Exit code 1")])]})
        self.execute(api)
        self.assertEqual(api.posts, ["actions/jobs/11/rerun"])

    def test_stale_event_and_attempt_cap_submit_nothing(self):
        for current, event in [(run(2), run()), (run(3), run(3))]:
            api = FakeAPI([current], {})
            self.execute(api, event)
            self.assertEqual(api.posts, [])

    def test_recheck_avoids_observed_manual_rerun_race(self):
        api = FakeAPI([run(), run(2, status="queued", conclusion=None)], {1: [(job(), [annotation()])]})
        self.execute(api)
        self.assertEqual(api.posts, [])

    def test_rejected_and_unacknowledged_posts_are_not_replayed(self):
        for error, responses in [(HTTPError("", 409, "", {}, None), [run(), run()]),
                                 (TimeoutError(), [run()] * 5)]:
            with self.subTest(error=error):
                api = FakeAPI(responses, {1: [(job(), [annotation()])]}, {"actions/jobs/11/rerun": error})
                self.execute(api)
                self.assertEqual(len(api.posts), 1)

    def test_fork_release_and_wrong_repo_never_get_a_token_operation(self):
        for ev in [run(head_repository={"id": 9}), run(path=".github/workflows/release.yml")]:
            api = FakeAPI([], {})
            self.execute(api, ev)
            self.assertEqual(api.posts, [])


if __name__ == "__main__":
    unittest.main()
