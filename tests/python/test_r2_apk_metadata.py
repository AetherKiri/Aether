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
    if src.startswith("s3://"):
        objects[dst] = {"ContentLength": objects[src]["ContentLength"]}
    else:
        obj = {"ContentLength": Path(src).stat().st_size}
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
elif args[:2] != ["s3", "ls"]:
    raise AssertionError(args)
"""


class AndroidMirror(unittest.TestCase):
    def publish(self, tag, *, drop_header=False, version_only=False):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apk = root / "app.apk"
            apk.write_bytes(b"test package")
            (root / "aws").write_text(FAKE_AWS)
            (root / "aws").chmod(0o755)
            state = root / "objects.json"
            env = dict(
                PATH=tmp + os.pathsep + os.environ["PATH"], STATE=str(state),
                RELEASE_TAG=tag, R2_PREFIX="/releases/", R2_ENDPOINT="https://example.invalid",
                R2_BUCKET="test", R2_ACCESS_KEY_ID="test",
                R2_VERSION_ONLY="1" if version_only else "0",
                R2_RETAIN_VERSIONS="5" if version_only else "0",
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
                self.assertEqual(base + "latest.json" in objects, "-" not in version)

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
