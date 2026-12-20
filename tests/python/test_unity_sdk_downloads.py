import base64
import hashlib
from pathlib import Path
import sys
import runpy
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

    def test_standalone_mac_il2cpp_profiles_cover_mono_sdks(self):
        package = REPO / "packages/AetherUnity"
        script = package / "runtime/apple/package_il2cpp_player.py"
        if not script.is_file():
            self.skipTest("AetherUnity submodule is absent")
        releases = set(runpy.run_path(str(script))["RELEASES"])
        players = set(unity_legacy_sdk.MAC_TARGETS) | set(unity_legacy_sdk.modern_mac_packs())
        # Unity 2017.4.8f1 has no standalone macOS IL2CPP build support.
        self.assertEqual(players - releases, {"2017.4.8f1"})

    def test_cached_download_rejects_unitychina_redirect(self):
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
                with self.assertRaisesRegex(ValueError, "unitychina.cn"):
                    unity_legacy_sdk.cached_download(
                        cache,
                        "https://download.unity3d.com/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg",
                        expected,
                    )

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

    def test_download_uses_release_after_official_failure(self):
        self.check_release_fallback(b"global", True)

    def test_download_rejects_wrong_digest_from_release(self):
        self.check_release_fallback(b"invalid", False)

    def check_release_fallback(self, release_payload, valid):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            asset = "UnitySetup-Test.pkg"
            expected = hashlib.sha256(b"global").hexdigest()
            commands = []

            def fake_run(cmd, **kwargs):
                commands.append(cmd)
                if cmd[0] == "curl":
                    Path(cmd[cmd.index("-o") + 1]).write_bytes(b"regional")
                    return mock.Mock(stdout="https://download.unitychina.cn/" + asset)
                out = Path(cmd[cmd.index("--output") + 1])
                self.assertFalse(out.exists())
                self.assertIn("github.com/AetherKiri/AetherUnity", cmd)
                self.assertIn("unity-sdk-cache", cmd)
                self.assertIn(asset, cmd)
                out.write_bytes(release_payload)
                return mock.Mock(stdout="")

            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=fake_run):
                def download():
                    return unity_legacy_sdk.download(cache, "revision", "Support/" + asset, expected)

                if valid:
                    self.assertEqual(download().read_bytes(), release_payload)
                    self.assertEqual(download().read_bytes(), release_payload)
                else:
                    with self.assertRaisesRegex(ValueError, "Release fallback checksum mismatch"):
                        download()
                    self.assertFalse((cache / "downloads" / asset).exists())
            self.assertEqual([cmd[0] for cmd in commands], ["curl", "gh"])

    def test_missing_gh_does_not_hide_official_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            official_error = unity_legacy_sdk.subprocess.CalledProcessError(22, ["curl"])
            with mock.patch.object(unity_legacy_sdk.subprocess, "run",
                                   side_effect=[official_error, FileNotFoundError("gh")]) as run:
                with self.assertRaisesRegex(RuntimeError, "gh is installed and authenticated") as raised:
                    unity_legacy_sdk.download(Path(tmp), "revision", "Support/SDK.pkg", "expected")
                self.assertIs(raised.exception.__cause__, official_error)
                self.assertEqual(run.call_count, 2)

    def test_non_unity_download_does_not_try_release(self):
        with tempfile.TemporaryDirectory() as tmp:
            official_error = unity_legacy_sdk.subprocess.CalledProcessError(22, ["curl"])
            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=official_error) as run:
                with self.assertRaises(unity_legacy_sdk.subprocess.CalledProcessError):
                    unity_legacy_sdk.cached_download(Path(tmp), "https://example.org/mono.pkg", "expected")
                run.assert_called_once()


if __name__ == "__main__":
    unittest.main()
