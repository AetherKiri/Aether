"""Build the shared release manifest and protect both channels during pruning."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys


def semver_key(version):
    core, _, prerelease = version.split("+", 1)[0].partition("-")
    numbers = tuple(int(part) for part in core.split("."))
    identifiers = tuple(
        (0, int(part)) if part.isdigit() else (1, part)
        for part in prerelease.split(".")
    )
    return numbers, not prerelease, identifiers


def release_entry():
    version = os.environ["VERSION"]
    tag = os.environ["TAG"]
    prefix = os.environ["PREFIX"]
    base = os.environ.get("R2_PUBLIC_BASE_URL", "").rstrip("/")
    preview = "-" in version.split("+", 1)[0]
    android = {
        "file": f"{prefix}android/{version}/{os.environ['FILENAME']}",
        "size_bytes": int(os.environ["SIZE"]),
        "sha256": os.environ["SHA256"],
        "content_type": "application/vnd.android.package-archive",
    }
    if base:
        android["url"] = f"{base}/{android['file']}"
    if not preview:
        android["latest_file"] = f"{prefix}android/latest/Aether-android-latest.apk"
        if base:
            android["latest_url"] = f"{base}/{android['latest_file']}"

    entry = {
        "project": "AetherKiri",
        "channel": "prerelease" if preview else "stable",
        "version": version,
        "tag": tag,
        "published_at": os.environ["PUBLISHED_AT"],
        "release_url": os.environ["RELEASE_URL"],
        "generated_at": os.environ["GENERATED_AT"],
        "android": android,
    }
    if os.environ.get("RELEASE_METADATA"):
        release = json.loads(Path(os.environ["RELEASE_METADATA"]).read_text(encoding="utf-8"))
        add_release_metadata(entry, release)
    return entry


def add_release_metadata(entry, release):
    tag = entry["tag"]
    preview = entry["channel"] == "prerelease"
    if release["tagName"] != tag or release["isDraft"] or release["isPrerelease"] != preview:
        raise ValueError("GitHub release does not match the tag and channel")
    entry["release_notes"] = release.get("body") or ""
    # Before the rename, the GitHub assets and versioned R2 keys used AetherKiri.
    prefix = "AetherKiri" if Path(entry["android"]["file"]).name.startswith("AetherKiri-") else "Aether"
    platforms = {
        f"{prefix}-{tag}-android.apk": "android",
        f"{prefix}-{tag}-macos.zip": "macos",
        f"{prefix}-{tag}-linux-x86_64.tar.gz": "linux",
    }
    for asset in release["assets"]:
        platform = platforms.get(asset["name"])
        if platform and asset["state"] == "uploaded" and asset["size"] > 0:
            entry.setdefault(platform, {})["github_url"] = asset["url"]


def backfill_stable_metadata(manifest):
    # A preview can be the first publish after migrating a stable-only manifest.
    # Look up the exact mirrored tag, which may differ from GitHub's latest.
    tag = manifest.get("tag")
    if not tag or "release_notes" in manifest or not os.environ.get("GITHUB_REPOSITORY"):
        return
    if tag not in (manifest["version"], "v" + manifest["version"]) or not re.fullmatch(
        r"v?[0-9]+\.[0-9]+\.[0-9]+(?:\+[0-9A-Za-z.-]+)?", tag
    ):
        raise ValueError("Unexpected stable tag in the existing R2 manifest")
    release = json.loads(subprocess.check_output([
        "gh", "release", "view", tag, "--repo", os.environ["GITHUB_REPOSITORY"],
        "--json", "tagName,isDraft,isPrerelease,body,assets",
    ]))
    add_release_metadata(manifest, release)


def merge_manifest(current, entry):
    # The root stays readable by clients expecting a stable-only latest.json.
    if current.get("schema_version", 1) not in (1, 2):
        raise ValueError("Unsupported manifest schema")
    preview = entry["channel"] == "prerelease"
    previous = current.get("prerelease", {}) if preview else current
    if previous.get("version") and semver_key(previous["version"]) > semver_key(entry["version"]):
        return False
    if preview:
        backfill_stable_metadata(current)
        current["prerelease"] = entry
    else:
        current.update(entry)
        for platform in ("macos", "linux"):
            if platform not in entry:
                current.pop(platform, None)
    current["schema_version"] = 2
    return True


def prune(listing, prefix, retain, manifest):
    protected = {manifest.get("version"), manifest.get("prerelease", {}).get("version")}
    versions = []
    for entry in listing.get("CommonPrefixes", []):
        key = entry.get("Prefix", "")
        name = key[len(prefix):-1]
        if key.startswith(prefix) and key.endswith("/") and re.fullmatch(
            r"[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?", name
        ):
            versions.append(name)
    for name in sorted(versions, key=semver_key, reverse=True)[retain:]:
        if name not in protected:
            print(f"{prefix}{name}/")


if __name__ == "__main__":
    directory = Path(sys.argv[2])
    output = directory / "latest.json"
    if sys.argv[1] == "merge":
        source = directory / "current-latest.json"
        data = json.loads(source.read_text(encoding="utf-8")) if source.exists() else {}
        candidate = release_entry()
        changed = merge_manifest(data, candidate)
        output.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(candidate["channel"] if changed else "unchanged")
    elif sys.argv[1] == "prune":
        prune(json.loads((directory / "version-prefixes.json").read_text(encoding="utf-8")),
              sys.argv[3], int(sys.argv[4]), json.loads(output.read_text(encoding="utf-8")))
