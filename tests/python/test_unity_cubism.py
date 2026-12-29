"""Exercise Unity staging without a private checkout or licensed SDK."""
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))

import stage_aether_unity
from unity_cubism import cubism_archive
import unity_legacy_sdk


def archive(sdk, target):
    path = sdk / "Core/lib" / target / "libLive2DCubismCore.a"
    path.parent.mkdir(parents=True)
    path.touch()
    return path


class UnityCubismTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name).resolve()
        env = mock.patch.dict(os.environ, {"AETHERKIRI_INTERNAL_DIR": str(self.root / "internal")}, clear=True)
        env.start()
        self.addCleanup(env.stop)

    def test_player_abis_and_optional_sdk(self):
        sdk = self.root / "external SDK"
        os.environ["AETHER_UNITY_CUBISM_SDK"] = str(sdk)
        for target in ("ios/Release-iphoneos", "macos/x86_64", "android/arm64-v8a", "linux/x86_64"):
            with self.subTest(target=target):
                platform = target.split("/")[0]
                self.assertIsNone(cubism_archive(platform))
                expected = archive(sdk, target)
                self.assertEqual(cubism_archive(platform), expected)

    def test_sdk_override_never_mixes_with_an_internal_checkout(self):
        internal = self.root / "internal/third_party/cubism"
        fallback = archive(internal, "linux/x86_64")
        self.assertEqual(cubism_archive("linux"), fallback)
        sdk = self.root / "external"
        os.environ["AETHER_UNITY_CUBISM_SDK"] = str(sdk)
        self.assertIsNone(cubism_archive("linux"))
        os.environ["AETHERKIRI_ENABLE_INTERNAL"] = "OFF"
        external = archive(sdk, "linux/x86_64")
        self.assertEqual(cubism_archive("linux"), external)
        del os.environ["AETHER_UNITY_CUBISM_SDK"]
        self.assertIsNone(cubism_archive("linux"))

    def test_missing_sdk_skips_apple_link_and_drops_cached_library(self):
        stale = self.root / "libLive2DCubismCore.dylib"
        stale.touch()
        with mock.patch("subprocess.run") as run:
            unity_legacy_sdk.build_mac_cubism(self.root)
            self.assertIsNone(stage_aether_unity.ios_cubism_framework(self.root))
            run.assert_not_called()
        self.assertFalse(stale.exists())
        self.assertFalse((self.root / "AetherUnityCubism.framework").exists())


if __name__ == "__main__":
    unittest.main()
