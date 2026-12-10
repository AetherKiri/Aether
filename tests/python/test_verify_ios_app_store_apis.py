import plistlib
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch
import zipfile


SCRIPT = Path(__file__).resolve().parents[2] / ".github/scripts/verify-ios-app-store-apis.py"
CHECKER = runpy.run_path(str(SCRIPT))
VERIFY = CHECKER["verify"]
MACH_O = b"\xcf\xfa\xed\xfe"


class AppleAPIVerificationTests(unittest.TestCase):
    def make_artifacts(self, root, info, binary):
        app = root / "Aether.app"
        framework = app / "Frameworks/Test.framework"
        framework.mkdir(parents=True)
        (framework / "Test").write_bytes(MACH_O + binary)
        (app / "Info.plist").write_bytes(plistlib.dumps(info))
        (app / "nonbinary").write_bytes(b"unused")
        ipa = root / "Aether.ipa"
        with zipfile.ZipFile(ipa, "w") as z:
            for item in app.rglob("*"):
                if item.is_file():
                    z.write(item, arcname="Payload/" + str(item.relative_to(root)))
        return app, ipa

    @staticmethod
    def fake_imports(args):
        assert args[:3] == ["xcrun", "dyld_info", "-imports"]
        return Path(args[3]).read_bytes()[4:]

    def verify_both(self, info, binary, expected_error=None):
        with tempfile.TemporaryDirectory() as tmp:
            for path in self.make_artifacts(Path(tmp), info, binary):
                with self.subTest(format=path.suffix):
                    with patch("subprocess.check_output", side_effect=self.fake_imports):
                        if expected_error:
                            with self.assertRaisesRegex(ValueError, expected_error):
                                VERIFY(path)
                        else:
                            VERIFY(path)

    def test_both_formats_scan_nested_mach_o_for_deprecated_imports(self):
        self.verify_both({}, b"_OBJC_CLASS_$_UIWebView", r"deprecated UIWebView")

    def test_both_formats_check_required_usage_descriptions(self):
        imported = b"_OBJC_CLASS_$_AVCaptureVideoDataOutput _OBJC_CLASS_$_CLLocationManager"
        self.verify_both({}, imported, r"requires NSCameraUsageDescription")
        self.verify_both({"NSCameraUsageDescription": "Photo import"}, imported,
                         r"requires NSLocationWhenInUseUsageDescription")
        self.verify_both({"NSCameraUsageDescription": "Photo import",
                          "NSLocationWhenInUseUsageDescription": "Location playback"}, imported)
