#!/usr/bin/env python3
"""Bootstrap CI's vcpkg checkout at the manifest's registry baseline."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid


def bootstrap_tool(root):
    command = ["bash", "./bootstrap-vcpkg.sh", "-disableMetrics"]
    result = subprocess.run(command, cwd=root, stderr=subprocess.PIPE, text=True)
    sys.stderr.write(result.stderr)
    if not result.returncode:
        return
    if not re.search(r"^curl: \(22\) .*returned error: 618\s*$", result.stderr, re.MULTILINE):
        result.check_returncode()
    # A cached GitHub redirect can point to an expired signed release asset.
    # Request a fresh URL while the pinned bootstrap still verifies the binary.
    print("Retrying vcpkg bootstrap with a fresh release URL", file=sys.stderr, flush=True)
    with tempfile.TemporaryDirectory(prefix="vcpkg-curl-") as curl_home:
        Path(curl_home, ".curlrc").write_text(f'url-query = "ci_retry={uuid.uuid4().hex}"\n')
        subprocess.run(command, cwd=root, env={**os.environ, "CURL_HOME": curl_home}, check=True)


def bootstrap(root, configuration, repository="https://github.com/microsoft/vcpkg.git"):
    baseline = json.loads(configuration.read_text())["default-registry"]["baseline"]
    if not re.fullmatch(r"[0-9a-f]{40}", baseline):
        raise ValueError("Expected a full vcpkg registry baseline commit")
    # Bootstrap itself downloads tools, before the binary-cache setup step.
    for variable in ("VCPKG_DOWNLOADS", "VCPKG_DEFAULT_BINARY_CACHE"):
        if os.environ.get(variable):
            Path(os.environ[variable]).mkdir(parents=True, exist_ok=True)
    root = root.resolve()
    if not root.exists():
        root.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["git", "clone", repository, str(root)], check=True)
    if not (root / ".git").exists():
        raise ValueError(f"Refusing to replace a non-git directory: {root}")
    previous = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"]).decode().strip()
    if subprocess.run(["git", "-C", str(root), "cat-file", "-e", baseline + "^{commit}"],
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
        subprocess.run(["git", "-C", str(root), "fetch", "--no-tags", "origin", baseline], check=True)
    subprocess.run(["git", "-C", str(root), "checkout", "--detach", baseline], check=True)
    if previous != baseline or not os.access(root / "vcpkg", os.X_OK):
        bootstrap_tool(root)
    if os.environ.get("GITHUB_ENV"):
        with open(os.environ["GITHUB_ENV"], "a") as output:
            output.write(f"VCPKG_ROOT={root}\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--configuration", type=Path, default=Path("vcpkg-configuration.json"))
    args = parser.parse_args()
    bootstrap(args.root, args.configuration)
