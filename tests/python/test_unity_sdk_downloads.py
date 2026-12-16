import base64
import hashlib
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))

import stage_unity_android
import stage_unity_linux
import unity_legacy_sdk


class UnitySDKDownloadTests(unittest.TestCase):
    def test_all_2020_and_2021_sdks_pin_global_digests_only(self):
        for version in ("2018.3.10f1", "2020.3.48f1", "2021.3.45f1", "2022.3.26f1"):
            ios_digest = unity_legacy_sdk.IOS_RELEASES[version][1]
            android_digest = stage_unity_android.PLAYERS[version][2]
            linux_digest = stage_unity_linux.LINUX_MODULES[version][3]
            for label, digest in (("iOS", ios_digest), ("Android", android_digest), ("Linux", linux_digest)):
                with self.subTest(platform=label, version=version):
                    self.assertIsInstance(digest, str)
                    self.assertTrue(digest.startswith("md5-"), f"{label} {version} should pin global md5 SRI")

    def test_lts_players_are_shared_across_platforms(self):
        catalogs = [unity_legacy_sdk.IOS_RELEASES, stage_unity_android.PLAYERS, stage_unity_linux.LINUX_MODULES]
        if (REPO / "packages/AetherUnity/dist/SHA256SUMS").is_file():
            catalogs.append(unity_legacy_sdk.modern_mac_packs())
        for catalog in catalogs:
            self.assertEqual({v for v in catalog if v.startswith(("2020.3.", "2021.3."))},
                             {"2020.3.48f1", "2021.3.45f1"})

    def test_cached_download_rejects_unitychina_payload_with_wrong_digest(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            payload = b"china-edition-binary"
            expected = "md5-" + base64.b64encode(hashlib.md5(payload).digest()).decode("ascii")

            def fake_curl(cmd, check, capture_output, text):
                Path(cmd[cmd.index("-o") + 1]).write_bytes(payload)
                return mock.Mock(
                    returncode=0,
                    stdout="https://download.unitychina.cn/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg",
                    stderr="",
                )

            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=fake_curl):
                with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                    unity_legacy_sdk.cached_download(
                        cache,
                        "https://download.unity3d.com/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg",
                        expected,
                    )

    def test_cached_download_accepts_unitychina_redirect_with_matching_digest(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            payload = b"official-package-with-matching-digest"
            expected = "md5-" + base64.b64encode(hashlib.md5(payload).digest()).decode("ascii")
            url = "https://download.unity3d.com/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg"

            def fake_curl(cmd, check, capture_output, text):
                Path(cmd[cmd.index("-o") + 1]).write_bytes(payload)
                return mock.Mock(
                    returncode=0,
                    stdout="https://download.unitychina.cn/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg",
                    stderr="",
                )

            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=fake_curl):
                downloaded = unity_legacy_sdk.cached_download(cache, url, expected)
            self.assertTrue(downloaded.is_file())
            self.assertEqual(downloaded.read_bytes(), payload)

    def test_cached_download_accepts_matching_global_sri(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            payload = b"global-edition-binary"
            expected = "md5-" + base64.b64encode(hashlib.md5(payload).digest()).decode("ascii")
            url = "https://download.unity3d.com/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg"

            def fake_curl(cmd, check, capture_output, text):
                Path(cmd[cmd.index("-o") + 1]).write_bytes(payload)
                return mock.Mock(returncode=0, stdout=url, stderr="")

            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=fake_curl):
                downloaded = unity_legacy_sdk.cached_download(cache, url, expected)
            self.assertTrue(downloaded.is_file())
            self.assertEqual(downloaded.read_bytes(), payload)


if __name__ == "__main__":
    unittest.main()
