import plistlib
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


REPO = Path(__file__).resolve().parents[2]
VERIFIER = REPO / ".github/scripts/verify-ios-app-store-apis.py"
UPLOAD_SCRIPT = REPO / ".github/scripts/upload-app-store-connect.sh"


def minimal_privacy_manifest():
    return plistlib.dumps({
        "NSPrivacyTracking": False,
        "NSPrivacyTrackingDomains": [],
        "NSPrivacyCollectedDataTypes": [],
        "NSPrivacyAccessedAPITypes": [
            {
                "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategorySystemBootTime",
                "NSPrivacyAccessedAPITypeReasons": ["35F9.1"],
            }
        ],
    })


class IOSAppStoreComplianceTests(unittest.TestCase):
    def run_verifier(self, entries):
        with tempfile.TemporaryDirectory() as tmp:
            ipa = Path(tmp) / "Aether.ipa"
            with zipfile.ZipFile(ipa, "w") as archive:
                for name, data in entries.items():
                    archive.writestr(name, data)
            return subprocess.run(
                [sys.executable, str(VERIFIER), str(ipa)],
                capture_output=True,
                text=True,
            )

    def test_unity_frameworks_with_privacy_manifests_pass(self):
        entries = {
            "Payload/Aether.app/Info.plist": plistlib.dumps({"CFBundleIdentifier": "org.aether.test"}),
        }
        for fw in ("UnityFramework", "AetherUnity2017", "AetherUnity2018", "AetherUnity2018_3_10",
                   "AetherUnity2020_3_20", "AetherUnity2020_3_48", "AetherUnity2021_3_15", "AetherUnity2021_3_45",
                   "AetherUnity2022_3_26", "AetherUnityManaged"):
            entries[f"Payload/Aether.app/Frameworks/{fw}.framework/Info.plist"] = plistlib.dumps({"CFBundleName": fw})
            entries[f"Payload/Aether.app/Frameworks/{fw}.framework/PrivacyInfo.xcprivacy"] = minimal_privacy_manifest()
        result = self.run_verifier(entries)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_missing_unity_framework_privacy_manifest_fails(self):
        for missing in ("AetherUnity2017", "AetherUnity2018", "AetherUnity2018_3_10", "AetherUnity2020_3_20",
                        "AetherUnity2020_3_48", "AetherUnity2021_3_15", "AetherUnity2021_3_45", "AetherUnity2022_3_26",
                        "AetherUnityManaged", "UnityFramework"):
            with self.subTest(missing=missing):
                entries = {
                    "Payload/Aether.app/Info.plist": plistlib.dumps({"CFBundleIdentifier": "org.aether.test"}),
                    f"Payload/Aether.app/Frameworks/{missing}.framework/Info.plist": plistlib.dumps({"CFBundleName": missing}),
                }
                result = self.run_verifier(entries)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"Payload/Aether.app/Frameworks/{missing}.framework/ is missing PrivacyInfo.xcprivacy", result.stderr)

    def test_empty_privacy_manifest_api_types_fails(self):
        entries = {
            "Payload/Aether.app/Info.plist": plistlib.dumps({"CFBundleIdentifier": "org.aether.test"}),
            "Payload/Aether.app/Frameworks/AetherUnity2017.framework/Info.plist": plistlib.dumps({"CFBundleName": "AetherUnity2017"}),
            "Payload/Aether.app/Frameworks/AetherUnity2017.framework/PrivacyInfo.xcprivacy": plistlib.dumps({
                "NSPrivacyTracking": False,
                "NSPrivacyAccessedAPITypes": [],
            }),
        }
        result = self.run_verifier(entries)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must declare NSPrivacyAccessedAPITypes", result.stderr)

    def test_invalid_framework_bundle_identifier_fails(self):
        entries = {
            "Payload/Aether.app/Info.plist": plistlib.dumps({"CFBundleIdentifier": "org.aether.test"}),
            "Payload/Aether.app/Frameworks/AetherUnity2021_3_45.framework/Info.plist": plistlib.dumps({
                "CFBundleIdentifier": "org.aetherkiri.aetherunity2021_3_45",
                "CFBundleName": "AetherUnity2021_3_45",
            }),
            "Payload/Aether.app/Frameworks/AetherUnity2021_3_45.framework/PrivacyInfo.xcprivacy": minimal_privacy_manifest(),
        }
        result = self.run_verifier(entries)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("invalid CFBundleIdentifier", result.stderr)

    def test_alicesoft_camera_import_is_rejected_even_with_a_camera_purpose(self):
        verifier = runpy.run_path(str(VERIFIER))
        app = "Payload/Aether.app/"
        camera_import = b"_OBJC_CLASS_$_AVCaptureVideoDataOutput"
        for framework, imports, should_pass in (
            ("AetherAliceSoft", camera_import, False),
            ("AetherAliceSoft", b"", True),
            ("UnityFramework", camera_import, True),
        ):
            with self.subTest(framework=framework, imports=imports):
                with tempfile.TemporaryDirectory() as tmp:
                    ipa = Path(tmp) / "Aether.ipa"
                    prefix = f"{app}Frameworks/{framework}.framework/"
                    with zipfile.ZipFile(ipa, "w") as archive:
                        archive.writestr(app + "Info.plist", plistlib.dumps({
                            "NSCameraUsageDescription": "Used by Unity games.",
                        }))
                        archive.writestr(prefix + framework, b"\xcf\xfa\xed\xfe")
                        if framework == "UnityFramework":
                            archive.writestr(prefix + "PrivacyInfo.xcprivacy", minimal_privacy_manifest())
                    with patch("subprocess.check_output", return_value=imports):
                        if should_pass:
                            verifier["verify"](ipa)
                        else:
                            with self.assertRaisesRegex(ValueError, "AetherAliceSoft.*unused camera API"):
                                verifier["verify"](ipa)

    def test_upload_script_does_not_wait_on_build_status(self):
        text = UPLOAD_SCRIPT.read_text()
        self.assertNotIn("--build-status", text)
        self.assertIn('echo "$platform package upload was accepted by App Store Connect."', text)
        syntax = subprocess.run(["bash", "-n", str(UPLOAD_SCRIPT)], capture_output=True, text=True)
        self.assertEqual(syntax.returncode, 0, syntax.stderr)


if __name__ == "__main__":
    unittest.main()
