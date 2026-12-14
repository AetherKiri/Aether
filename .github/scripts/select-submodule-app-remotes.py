"""Emit the App-authorized subset of GitHub submodule URLs as a TSV plan."""

import argparse
import re
import subprocess
import sys


GITHUB_REPO = re.compile(
    r"(?:https://github\.com/|ssh://git@github\.com/|git@github\.com:)"
    r"([a-z0-9][a-z0-9-]*)/([a-z0-9_.-]+?)(?:\.git)?",
    re.IGNORECASE,
)
FULL_NAME = re.compile(r"([a-z0-9][a-z0-9-]*)/([a-z0-9_.-]+)", re.IGNORECASE)


def submodules():
    result = subprocess.run(
        ["git", "config", "-z", "-f", ".gitmodules", "--get-regexp",
         r"^submodule\..*\.(url|path|branch)$"],
        capture_output=True, text=True,
    )
    if result.returncode == 1 and not result.stderr:
        return {}
    result.check_returncode()
    config = {}
    for entry in result.stdout.rstrip("\0").split("\0"):
        key, _, value = entry.partition("\n")
        name, _, field = key.rpartition(".")
        config.setdefault(name, {})[field] = value
    return config


def select_remotes(config, installation_names, owner, excluded, checkout_paths=False):
    installed = {}
    for full_name in installation_names:
        match = FULL_NAME.fullmatch(full_name.strip())
        if match and match[1].casefold() == owner.casefold() and match[2].strip("."):
            installed[full_name.strip().casefold()] = match[2]
    rows = set()
    for fields in config.values():
        if not fields.get("path") or fields["path"] in excluded:
            continue
        original = fields.get("url", "")
        match = GITHUB_REPO.fullmatch(original)
        if not match or not match[2].strip("."):
            continue
        repo = installed.get(f"{match[1]}/{match[2]}".casefold())
        if not repo:
            continue
        # Preserve URL case and the .git suffix exactly for path-scoped Git credentials.
        suffix = ".git" if original.lower().endswith(".git") else ""
        https = f"https://github.com/{match[1]}/{match[2]}{suffix}"
        if checkout_paths:
            path = fields["path"]
            if not re.fullmatch(r"packages/[A-Za-z0-9_.-]+", path) or path.split("/")[-1] in (".", ".."):
                raise ValueError("Invalid submodule checkout path")
            rows.add((repo, original, https, path))
            continue
        branch = fields.get("branch")
        ref = f"refs/heads/{branch}" if branch else "HEAD"
        if branch:
            subprocess.run(["git", "check-ref-format", ref], check=True,
                           stdout=subprocess.DEVNULL)
        rows.add((repo, original, https, ref))
    return sorted(rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--owner", required=True)
    parser.add_argument("--exclude", action="append", default=[])
    parser.add_argument("--checkout-paths", action="store_true",
                        help="emit checkout paths instead of tracking refs")
    args = parser.parse_args()
    for row in select_remotes(submodules(), sys.stdin, args.owner, set(args.exclude),
                              checkout_paths=args.checkout_paths):
        print("\t".join(row))


if __name__ == "__main__":
    main()
