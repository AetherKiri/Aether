"""Build the shared release manifest and protect both channels during pruning."""

import json
import os
from pathlib import Path
import re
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
        if release["tagName"] != tag or release["isDraft"] or release["isPrerelease"] != preview:
            raise ValueError("GitHub release does not match the tag and channel")
        entry["release_notes"] = release.get("body") or ""
        platforms = {
            f"Aether-{tag}-android.apk": "android",
            f"Aether-{tag}-macos.zip": "macos",
            f"Aether-{tag}-linux-x86_64.tar.gz": "linux",
        }
        for asset in release["assets"]:
            platform = platforms.get(asset["name"])
            if platform and asset["state"] == "uploaded" and asset["size"] > 0:
                entry.setdefault(platform, {})["github_url"] = asset["url"]
    return entry


def merge_manifest(current, entry):
    # The root stays readable by clients expecting a stable-only latest.json.
    if current.get("schema_version", 1) not in (1, 2):
        raise ValueError("Unsupported manifest schema")
    preview = entry["channel"] == "prerelease"
    previous = current.get("prerelease", {}) if preview else current
    if previous.get("version") and semver_key(previous["version"]) > semver_key(entry["version"]):
        return False
    if preview:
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
