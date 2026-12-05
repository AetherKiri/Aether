const { SUBMISSION_ID, FORMS_API_URL, FORMS_RUNNER_SECRET, GH_TOKEN, GITHUB_API_URL, GITHUB_REPOSITORY } = process.env;
if (!/^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/.test(SUBMISSION_ID ?? "")) {
  throw new Error("Invalid submission receipt ID");
}
if (!FORMS_API_URL || !FORMS_RUNNER_SECRET || !GH_TOKEN || !GITHUB_API_URL || !GITHUB_REPOSITORY) {
  throw new Error("Website feedback configuration is incomplete");
}
const api = new URL(FORMS_API_URL);
if (api.origin !== FORMS_API_URL || api.protocol !== "https:") {
  throw new Error("FORMS_API_URL must be an HTTPS origin");
}
const receiptUrl = new URL("/runner/" + SUBMISSION_ID, api);
const issuesUrl = new URL("/repos/" + GITHUB_REPOSITORY + "/issues", GITHUB_API_URL);
const marker = "<!-- aether-website-feedback: " + SUBMISSION_ID + " -->";

async function request(url, token, options = {}) {
  const response = await fetch(url, {
    ...options,
    redirect: "error",
    signal: AbortSignal.timeout(15_000),
    headers: {
      Authorization: "Bearer " + token,
      Accept: "application/vnd.github+json",
      "Content-Type": "application/json",
      "User-Agent": "Aether-website-feedback-runner",
    },
  });
  if (!response.ok) throw new Error(options.method + " " + url.pathname + " returned HTTP " + response.status);
  return response;
}

async function findPublishedIssue(createdAt) {
  const url = new URL(issuesUrl);
  url.searchParams.set("state", "all");
  url.searchParams.set("since", new Date(Date.parse(createdAt) - 60_000).toISOString());
  url.searchParams.set("per_page", "100");
  for (let page = 1; ; page++) {
    url.searchParams.set("page", String(page));
    const response = await request(url, GH_TOKEN, { method: "GET" });
    const issues = await response.json();
    const matching = issues.find((issue) =>
      !issue.pull_request && issue.user?.login === "github-actions[bot]" &&
      issue.body?.split("\n", 1)[0] === marker,
    );
    if (matching) return matching.number;
    if (!response.headers.get("Link")?.includes('rel="next"')) return null;
  }
}

const receipt = await (await request(receiptUrl, FORMS_RUNNER_SECRET, { method: "GET" })).json();
if (receipt.status === "published" || receipt.status === "failed") {
  console.log("Feedback receipt status: " + receipt.status);
  process.exit(0);
}
if (receipt.status !== "pending" || receipt.issue?.body?.split("\n", 1)[0] !== marker) {
  throw new Error("Unexpected feedback receipt response");
}

let issueNumber = await findPublishedIssue(receipt.createdAt);
if (issueNumber === null) {
  const response = await request(issuesUrl, GH_TOKEN, {
    method: "POST",
    body: JSON.stringify(receipt.issue),
  });
  ({ number: issueNumber } = await response.json());
}
if (!Number.isSafeInteger(issueNumber) || issueNumber < 1) throw new Error("Invalid GitHub issue number");

for (let attempt = 1; ; attempt++) {
  try {
    await request(receiptUrl, FORMS_RUNNER_SECRET, {
      method: "PUT",
      body: JSON.stringify({ issueNumber }),
    });
    break;
  } catch (error) {
    if (attempt === 3) throw error;
    await new Promise((resolve) => setTimeout(resolve, 1000 * attempt));
  }
}
console.log("Published issue #" + issueNumber);
