import hashlib
import importlib.util
from pathlib import Path
import shutil
import ssl
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("verify_apk", ROOT / ".github/scripts/verify-android-apk.py")
verify_apk = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(verify_apk)


class BuildIdentityTests(unittest.TestCase):
    fingerprint = hashlib.sha256(b"release").hexdigest()
    official = ssl.DER_cert_to_PEM_cert(b"release")
    other = ssl.DER_cert_to_PEM_cert(b"debug")
    release = "package: name='org.github.krkr2.aetherkiri' versionCode='123' versionName='1.2.3'\n"
    debug = "package: name='com.aetherkiri.aether.debug' versionCode='123' versionName='1.2.3'\napplication-debuggable\n"

    def test_valid_debug_and_release(self):
        verify_apk.check_identity(self.release, self.official, self.fingerprint, "1.2.3", "123")
        verify_apk.check_identity(self.debug, self.other, self.fingerprint, None, None)

    def test_ci_debug_rejects_a_changed_key(self):
        debug_fingerprint = hashlib.sha256(b"debug").hexdigest()
        verify_apk.check_identity(self.debug, self.other, self.fingerprint, None, None, debug_fingerprint)
        with self.assertRaisesRegex(ValueError, "persistent CI debug"):
            verify_apk.check_identity(self.debug, self.other, self.fingerprint, None, None, "de" * 32)

    def test_apksigner_labels_do_not_determine_identity(self):
        for label in ("Signer #1", "V2 Signer:", "V3.0 Signer:"):
            with self.subTest(label=label):
                summary = f"{label} certificate SHA-256 digest: {self.fingerprint}\n"
                verify_apk.check_identity(self.release, summary + self.official, self.fingerprint, "1.2.3", "123")
                for output in (summary, summary + self.other, summary + self.official + self.other):
                    with self.assertRaises(ValueError):
                        verify_apk.check_identity(self.release, output, self.fingerprint, "1.2.3", "123")

    def test_reject_misconfigured_signing_and_wrong_metadata(self):
        for manifest, cert, version, code in (
            (self.debug, self.official, None, None),
            (self.release, self.other, "1.2.3", "123"),
            (self.release, self.official + "\n" + self.other, "1.2.3", "123"),
            (self.release, self.official, "1.2.4", "123"),
            (self.release, self.official, "1.2.3", "124"),
            (self.release + "application-debuggable\n", self.official, "1.2.3", "123"),
            (self.debug.replace(".debug'", "'"), self.other, None, None),
            (self.release, "", "1.2.3", "123"),
        ):
            with self.subTest(manifest=manifest, cert=cert), self.assertRaises(ValueError):
                verify_apk.check_identity(manifest, cert, self.fingerprint, version, code)

    def test_stage_checkout_commit_and_clear_when_unavailable(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            target = root / "apps/godot_app/data/build_commit.txt"
            target.parent.mkdir(parents=True)
            script = root / "scripts/stage_build_commit.sh"
            script.parent.mkdir()
            shutil.copy(ROOT / "scripts" / script.name, script)
            subprocess.run(["git", "init", "-q"], cwd=root, check=True)
            target.write_text("stale")
            subprocess.run(["bash", script], cwd=root, check=True)
            self.assertEqual(target.read_text().strip(), "")
            subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.org",
                            "-c", "commit.gpgsign=false", "commit", "-qm", "test", "--allow-empty"], cwd=root, check=True)
            subprocess.run(["bash", script], cwd=root, check=True)
            self.assertEqual(target.read_bytes(), subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root))


if __name__ == "__main__":
    unittest.main()
