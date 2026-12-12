# CI infrastructure retries

Android, iOS, macOS and Linux now have independent Build workflows.
Use the corresponding workflow on the Actions tab to dispatch or rerun a
platform. The four required job names and versioned Release artifact names
are unchanged. A tagged Release still builds all four platforms before
uploading to App Store Connect and publishing the GitHub Release.

The retry listener admits only same-repository PRs and builds on main from
the four platform workflows or Flutter Host. It reads GitHub check annotations
and checks job state for explicit hosted-runner failures, plus a known
GitHub unavailability error during the public vcpkg checkout. It doesn't
run fork PR code, reuse triggering artifacts, or automatically retry Release,
ordinary build/test failures, cancelled runs or unknown download errors.
In a failed run, GitHub can mark a job as cancelled when no hosted runner
acquired it. Only an explicit acquisition error with no runner or steps
qualifies that cancelled job for a retry.
The trusted listener runs from its own pinned workflow revision.

A run gets at most two additional attempts, counting manual reruns too.
Before each job rerun, the listener checks that the attempt is still
current and that the source branch still points to the same commit.
Only first attempts can cancel an in-progress build in the same concurrency
group. The listener polls the same run for an attempt it requested, so
the second retry doesn't depend on a follow-up workflow_run delivery.
It doesn't replay rejected or ambiguous write requests. If a job cannot
be classified, or the listener times out, inspect it in Actions.

The vcpkg bootstrap has a separate bounded download retry after its normal
curl retries are exhausted. The final error determines whether to make one
extra pass for 429/500/502/503/504 or request a fresh signed-asset URL for
GitHub's existing 618 case. It keeps checksum
verification, and does not retry unknown 6xx responses.
