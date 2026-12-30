import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / ".github/scripts/publish-r2-release.sh"

# Emulate the R2 behavior where a server-side multipart copy retains the
# length of the APK but loses its custom headers.
FAKE_AWS = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path

args = sys.argv[3:]
state = Path(os.environ["STATE"])
objects = json.loads(state.read_text()) if state.exists() else {}
if args[:2] == ["s3", "cp"]:
    src, dst = args[2:4]
    if src.startswith("s3://") and not dst.startswith("s3://"):
        Path(dst).write_text(objects[src]["body"])
    elif src.startswith("s3://"):
        objects[dst] = {"ContentLength": objects[src]["ContentLength"]}
    else:
        obj = {"ContentLength": Path(src).stat().st_size}
        if dst.endswith(".json"):
            obj["body"] = Path(src).read_text()
        for name in ("content-disposition", "content-type", "cache-control", "metadata"):
            if "--" + name in args:
                obj[name] = args[args.index("--" + name) + 1]
        if os.getenv("DROP_HEADER") and "/AetherKiri-" in dst:
            obj.pop("metadata", None)
        objects[dst] = obj
    state.write_text(json.dumps(objects))
elif args[:2] == ["s3api", "head-object"]:
    obj = objects["s3://test/" + args[args.index("--key") + 1]]
    query = args[args.index("--query") + 1]
    if query == "Metadata.sha256":
        print(obj.get("metadata", "None").split("=")[-1])
    else:
        print(obj[query])
elif args[:2] == ["s3", "ls"]:
    if args[2] + "latest.json" in objects:
        print("   100 latest.json")
elif args[:2] == ["s3api", "list-objects-v2"]:
    prefix = args[args.index("--prefix") + 1]
    versions = ["1.0.0", "1.2.7", "1.2.8-alpha.10", "1.2.9", "latest"]
    print(json.dumps({"CommonPrefixes": [{"Prefix": prefix + v + "/"} for v in versions]}))
elif args[:2] == ["s3", "rm"]:
    print("pruned", args[2])
else:
    raise AssertionError(args)
"""


class AndroidMirror(unittest.TestCase):
    def publish(self, tag, *, drop_header=False, version_only=False, previous=None, retain=0, store_only_apple=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk = root / "app.apk"
            apk.write_bytes(b"test package")
            (root / "aws").write_text(FAKE_AWS)
            (root / "aws").chmod(0o755)
            (root / "gh").write_text("""#!/usr/bin/env python3
import json, sys
assert sys.argv[1:6] == ["release", "view", "1.2.7", "--repo", "test/repo"]
print(json.dumps({
    "tagName": "1.2.7", "isDraft": False, "isPrerelease": False,
    "body": "## What's Changed\\n* 更新 [#1](https://example.org/1)",
    "assets": [
        {"name": "AetherKiri-1.2.7-" + suffix, "state": "uploaded", "size": 1024,
         "url": "https://example.org/AetherKiri-1.2.7-" + suffix}
        for suffix in ("android.apk", "macos.zip", "linux-x86_64.tar.gz")
    ],
}))
""")
            (root / "gh").chmod(0o755)
            state = root / "objects.json"
            if previous is not None:
                state.write_text(json.dumps(previous))
            metadata = root / "metadata.json"
            assets = [("android.apk", "uploaded"), ("macos.zip", "uploaded"), ("linux-x86_64.tar.gz", "starter")]
            if store_only_apple:
                assets = [("android.apk", "uploaded"), ("linux-x86_64.tar.gz", "uploaded")]
            metadata.write_text(json.dumps({
                "tagName": tag, "isDraft": False, "isPrerelease": "-" in tag,
                "body": "更新 " + tag,
                "assets": [
                    {"name": f"Aether-{tag}-{suffix}", "state": status, "size": 1024,
                     "url": f"https://github.com/AetherKiri/Aether/releases/download/{tag}/Aether-{tag}-{suffix}"}
                    for suffix, status in assets
                ],
            }))
            env = dict(
                RELEASE_PUBLISHED_AT="2026-01-01T00:00:00Z", GITHUB_REPOSITORY="test/repo",
                RELEASE_METADATA=str(metadata), R2_PUBLIC_BASE_URL="https://dl.colorcard.cc",
                PATH=tmp + os.pathsep + os.environ["PATH"], STATE=str(state),
                RELEASE_TAG=tag, R2_PREFIX="/releases/", R2_ENDPOINT="https://example.invalid",
                R2_BUCKET="test", R2_ACCESS_KEY_ID="test",
                R2_VERSION_ONLY="1" if version_only else "0",
                R2_RETAIN_VERSIONS="5" if version_only else str(retain),
                R2_SECRET_ACCESS_KEY="test", DROP_HEADER="1" if drop_header else "",
            )
            result = subprocess.run(["bash", str(SCRIPT), str(apk)], env=env,
                                    capture_output=True, text=True)
            return result, json.loads(state.read_text())

    def test_versioned_apks_have_identical_headers(self):
        for version in ("1.2.8-alpha.3", "1.2.8"):
            with self.subTest(version=version):
                result, objects = self.publish(version)
                self.assertEqual(result.returncode, 0, result.stderr)
                base = "s3://test/releases/"
                prefix = base + "android/" + version + "/"
                name = f"Aether-{version}-android.apk"
                obj = objects[prefix + name]
                self.assertEqual(obj, objects[prefix + f"AetherKiri-{version}-android.apk"])
                digest = hashlib.sha256(b"test package").hexdigest()
                self.assertEqual(obj["metadata"], "sha256=" + digest)
                self.assertEqual(obj["content-disposition"], f'attachment; filename="{name}"')
                manifest = json.loads(objects[base + "latest.json"]["body"])
                if "-" in version:
                    self.assertNotIn("version", manifest)
                    self.assertEqual(manifest["prerelease"]["version"], version)
                    self.assertFalse(any("/latest/" in key for key in objects))
                else:
                    self.assertEqual(manifest["version"], version)
                    for name in ("Aether", "AetherKiri"):
                        alias = objects[base + f"android/latest/{name}-android-latest.apk"]
                        self.assertEqual(alias["metadata"], "sha256=" + digest)

    def test_store_only_apple_release_retires_previous_mac_zip(self):
        pointer = "s3://test/releases/latest.json"
        old = {"version": "1.2.8", "macos": {"github_url": "https://example.org/old-macos.zip"}}
        result, objects = self.publish("1.2.9", previous={pointer: {"body": json.dumps(old)}}, store_only_apple=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        entry = json.loads(objects[pointer]["body"])
        self.assertNotIn("macos", entry)
        self.assertTrue(entry["linux"]["github_url"].endswith("Aether-1.2.9-linux-x86_64.tar.gz"))
        self.assertTrue(entry["android"]["github_url"].endswith("Aether-1.2.9-android.apk"))

    def test_merge_preserves_channels_and_retention(self):
        pointer = "s3://test/releases/latest.json"
        old = {"version": "1.2.7", "android": {"file": "android/1.2.7/AetherKiri-1.2.7-android.apk"}}
        objects = {pointer: {"body": json.dumps(old)}}
        result, objects = self.publish("1.2.8-alpha.10", previous=objects, retain=1)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("pruned s3://test/releases/android/1.0.0/", result.stdout)
        self.assertEqual(result.stdout.count("pruned "), 1)
        data = json.loads(objects[pointer]["body"])
        self.assertEqual(data["android"], old["android"])
        self.assertEqual(data["version"], "1.2.7")
        preview = data["prerelease"]
        self.assertEqual(preview["release_notes"], "更新 1.2.8-alpha.10")
        self.assertTrue(preview["macos"]["github_url"].endswith("-macos.zip"))
        self.assertNotIn("linux", preview)
        self.assertNotIn("latest_url", preview["android"])
        self.assertTrue(preview["android"]["github_url"].endswith("-android.apk"))
        result, objects = self.publish("1.2.8", previous=objects)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(objects[pointer]["body"])
        self.assertEqual(data["version"], "1.2.8")
        self.assertEqual(data["prerelease"], preview)
        self.assertEqual(data["schema_version"], 2)
        self.assertEqual(data["android"]["latest_url"], "https://dl.colorcard.cc/releases/android/latest/Aether-android-latest.apk")
        for older in ("1.2.8-alpha.2", "1.2.7"):
            result, objects = self.publish(older, previous=objects)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(objects[pointer]["body"]), data)

    def test_first_preview_backfills_stable_release_notes_and_assets(self):
        pointer = "s3://test/releases/latest.json"
        old = {
            "channel": "stable", "version": "1.2.7", "tag": "1.2.7",
            "android": {"file": "android/1.2.7/AetherKiri-1.2.7-android.apk", "size_bytes": 1024},
        }
        result, objects = self.publish("1.2.8-alpha.4", previous={pointer: {"body": json.dumps(old)}})
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(objects[pointer]["body"])
        self.assertEqual(data["release_notes"], "## What's Changed\n* 更新 [#1](https://example.org/1)")
        self.assertEqual(data["prerelease"]["release_notes"], "更新 1.2.8-alpha.4")
        self.assertEqual(data["android"]["file"], old["android"]["file"])
        for platform in ("android", "macos", "linux"):
            self.assertIn("AetherKiri-1.2.7-", data[platform]["github_url"])
        self.assertFalse(any("/latest/" in key for key in objects))

    def test_invalid_manifest_blocks_promotion(self):
        pointer = "s3://test/releases/latest.json"
        result, objects = self.publish("1.2.8", previous={pointer: {"body": "{"}})
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(objects[pointer]["body"], "{")
        self.assertFalse(any("/latest/" in path for path in objects))

    def test_repair_is_confined_to_version_directory(self):
        # The fake CLI rejects pruning, even with retention enabled.
        for tag in ("1.2.8-alpha.3", "v1.2.8"):
            with self.subTest(tag=tag):
                result, objects = self.publish(tag, version_only=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                version = tag.lstrip("v")
                prefix = f"s3://test/releases/android/{version}/"
                self.assertEqual(set(objects), {
                    prefix + f"Aether-{version}-android.apk",
                    prefix + f"AetherKiri-{version}-android.apk",
                    prefix + "SHA256SUMS.txt",
                })

    def test_legacy_metadata_failure_blocks_promotion(self):
        result, objects = self.publish("1.2.8", drop_header=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sha256 metadata mismatch", result.stderr)
        self.assertFalse(any("latest" in path or "SHA256SUMS" in path for path in objects))


if __name__ == "__main__":
    unittest.main()
