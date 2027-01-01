import base64
import hashlib
from pathlib import Path
import os
import shutil
import subprocess
import sys
import runpy
import tempfile
import unittest
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))

import stage_unity_android
import unity_mobile_il2cpp
import stage_unity_linux
import unity_legacy_sdk


class UnitySDKDownloadTests(unittest.TestCase):
    def test_all_2020_and_2021_sdks_pin_global_digests_only(self):
        for version in ("2018.3.10f1", "2020.3.48f1", "2021.3.45f1", "2022.3.26f1"):
            ios_digest = unity_legacy_sdk.IOS_RELEASES[version][1]
            android_digest = stage_unity_android.PLAYERS[version][2] if unity_mobile_il2cpp.MANIFEST.is_file() else None
            linux_digest = stage_unity_linux.LINUX_MODULES[version][3]
            for label, digest in (("iOS", ios_digest), ("Android", android_digest), ("Linux", linux_digest)):
                if label == "Android" and android_digest is None: continue
                with self.subTest(platform=label, version=version):
                    self.assertIsInstance(digest, str)
                    self.assertTrue(digest.startswith("md5-"), f"{label} {version} should pin global md5 SRI")

    def test_lts_players_are_shared_across_platforms(self):
        catalogs = [unity_legacy_sdk.IOS_RELEASES, stage_unity_linux.LINUX_MODULES]
        if unity_mobile_il2cpp.MANIFEST.is_file():
            catalogs.append(stage_unity_android.PLAYERS)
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

    def test_mobile_il2cpp_matches_desktop_without_duplicate_players(self):
        if not unity_mobile_il2cpp.MANIFEST.is_file():
            self.skipTest("AetherUnity submodule is absent")
        desktop = runpy.run_path(str(unity_mobile_il2cpp.RUNTIME / "apple/package_il2cpp_player.py"))
        releases, aliases = unity_mobile_il2cpp.players()
        self.assertEqual(set(releases), set(desktop["RELEASES"]))
        self.assertEqual(aliases, desktop["ALIASES"])
        self.assertEqual(aliases["6000.0.71f1"], "6000.0.48f1")
        self.assertEqual(aliases["6000.3.28f1"], "6000.3.18f1")
        self.assertIn("2019.4.40f1", releases)
        self.assertEqual(set(unity_legacy_sdk.IOS_RELEASES) - set(releases), {"2017.4.8f1"})
        modules = stage_unity_android.player_modules()
        native = stage_unity_android.version_map()
        mono = stage_unity_android.version_map(mono=True)
        self.assertEqual(set(modules), set(native.values()) | set(mono.values()))
        self.assertEqual(len(modules), len({tuple(v.split(".")[:2]) for v in modules}))
        self.assertFalse(set(releases) - set(native))
        for version in mono.keys() & native.keys():
            self.assertEqual(mono[version], native[version])
        self.assertEqual(native["2022.3.10f1"], "2022.3.26f1")
        self.assertEqual(mono["2019.4.40f1"], native["2019.4.40f1"])
        self.assertEqual(mono["6000.0.31f1"], "6000.0.48f1")
        self.assertEqual(mono["6000.3.12f1"], "6000.3.18f1")
        self.assertEqual(len({stage_unity_android.android_lib_tag(v) for v in modules}), len(modules))
        self.assertEqual(len({unity_legacy_sdk.ios_framework_name(v) for v in modules}), len(modules))
        for name, row in releases.items():
            if name in modules:
                self.assertEqual(modules[name][:2], (name, row["revision"]))
            if name in unity_legacy_sdk.IOS_RELEASES:
                self.assertEqual(unity_legacy_sdk.IOS_RELEASES[name][0], row["revision"])
            for platform in ("ios", "android"):
                self.assertEqual(len(base64.b64decode(row[platform].removeprefix("md5-"), validate=True)), 16)
        with tempfile.TemporaryDirectory() as tmp:
            assets = Path(tmp)
            for name in modules:
                (assets / name).mkdir()
                (assets / name / "pack-id").touch()
            stage_unity_android.write_player_catalog(assets)
            self.assertEqual({p.parent.name: p.read_text() for p in assets.glob("*/il2cpp-sdk")},
                             native)
            self.assertEqual({p.parent.name: p.read_text() for p in assets.glob("*/mono")}, mono)
            self.assertFalse(any((assets / name / "pack-id").exists() for name in aliases))
            (assets / "2019.4.40f1/pack-id").unlink()
            with self.assertRaisesRegex(ValueError, "2019.4.40f1"):
                stage_unity_android.write_player_catalog(assets)

    def test_mobile_il2cpp_stages_sljit_license_only_on_android(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(unity_mobile_il2cpp.subprocess, "run"):
            cache = Path(tmp)
            for platform in ("ios", "android"):
                build = cache / f"il2cpp-{platform}-arm64"
                build.mkdir()
                assets = cache / platform
                assets.mkdir()
                for name in unity_mobile_il2cpp.LICENSES:
                    (build / name).write_text("common")
                ndk = cache / "ndk" if platform == "android" else None
                if ndk:
                    (build / "SLJIT-LICENSE.txt").write_text("compiler")
                unity_mobile_il2cpp.build_vm(cache, assets, ndk)
                self.assertEqual((assets / "SLJIT-LICENSE.txt").exists(), platform == "android")

    def test_android_il2cpp_player_requires_available_exports(self):
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(unity_mobile_il2cpp, "players", return_value=({"2019.4.40f1": {}}, {})), \
                mock.patch.object(stage_unity_android.subprocess, "check_output", return_value=b"il2cpp_init\n"):
            lib = Path(tmp) / "libaetherunity2019_4_40unity.so"
            lib.write_bytes(b"\0il2cpp_init\0il2cpp_data\0")
            stage_unity_android.verify_scripting_exports(lib.parent, "llvm-nm")
            lib.write_bytes(lib.read_bytes() + b"il2cpp_runtime_invoke\0")
            with self.assertRaisesRegex(ValueError, "il2cpp_runtime_invoke"):
                stage_unity_android.verify_scripting_exports(lib.parent, "llvm-nm")

    def test_android_data_apk_consumes_imported_scene_streams(self):
        sdk = os.environ.get("ANDROID_SDK_ROOT") or os.environ.get("ANDROID_HOME")
        if not sdk or not shutil.which("java") or not shutil.which("javac"):
            self.skipTest("Android SDK and JDK required")
        platforms = {int(path.parent.name[8:]): path for path in (Path(sdk) / "platforms").glob("android-*/android.jar")
                     if path.parent.name[8:].isdigit()}
        if not platforms:
            self.skipTest("No installed Android platform")
        android = platforms[max(platforms)]
        with tempfile.TemporaryDirectory() as classes:
            subprocess.run(["javac", "-encoding", "UTF-8", "-cp", android, "-d", classes,
                            REPO / "bridge/unity_runtime/android/GameImport.java",
                            REPO / "bridge/unity_runtime/android/UnityViewport.java",
                            REPO / "tests/unity_runtime/android/GameImportTest.java"], check=True)
            subprocess.run(["java", "-cp", os.pathsep.join((classes, str(android))),
                            "org.aether.unity.GameImportTest"], check=True)

    def test_android_unity6_mono_requires_player_debug_api(self):
        version = "6000.3.18f1"
        player = (version, "revision", "checksum", "pkg")
        with tempfile.TemporaryDirectory() as tmp, \
                mock.patch.object(stage_unity_android, "PLAYERS", {version: player}), \
                mock.patch.object(stage_unity_android.subprocess, "check_output") as nm:
            libs = Path(tmp)
            (libs / "libaetherunity6000_3_18unity.so").write_bytes(b"\0il2cpp_init\0il2cpp_debug_foreach_method\0")
            nm.return_value = b"il2cpp_init\n"
            with self.assertRaisesRegex(ValueError, "il2cpp_debug_foreach_method"):
                stage_unity_android.verify_scripting_exports(libs, "llvm-nm", mono=True)
            self.assertEqual(nm.call_args.args[0][-1], libs / "libil2cpp.so")
            nm.return_value += b"il2cpp_debug_foreach_method\n"
            stage_unity_android.verify_scripting_exports(libs, "llvm-nm", mono=True)

    def test_ios_unity6_mono_shares_the_exact_il2cpp_player(self):
        for version in ("6000.0.31f1", "6000.1.7f1"):
            with self.subTest(version=version):
                release = unity_mobile_il2cpp.players()[0][version]
                self.assertEqual(unity_legacy_sdk.IOS_RELEASES[version], (release["revision"], release["ios"]))

    def test_ios_shared_player_routes_every_scripting_import_through_dispatch(self):
        def binding(symbol, framework):
            return f"    (undefined) external _{symbol} (from {framework})\n"

        binary = Path("AetherUnity6000_0_31")
        symbols = (binding("il2cpp_init", unity_mobile_il2cpp.BRIDGE_NAME)
                   + binding("AetherUnityConfigureLegacyMono", "AetherUnityManaged"))
        with mock.patch.object(unity_mobile_il2cpp.subprocess, "check_output") as nm:
            nm.return_value = symbols
            unity_mobile_il2cpp.verify_ios_dispatch(binary)
            for wrong in ("AetherUnityManaged", unity_mobile_il2cpp.VM_NAME):
                with self.subTest(wrong=wrong), self.assertRaisesRegex(ValueError, "script bindings"):
                    nm.return_value = symbols + binding("il2cpp_field_get_object", wrong)
                    unity_mobile_il2cpp.verify_ios_dispatch(binary)
            nm.return_value = binding("AetherUnityBindScripting", unity_mobile_il2cpp.BRIDGE_NAME)
            with self.assertRaisesRegex(ValueError, "script bindings"):
                unity_mobile_il2cpp.verify_ios_dispatch(binary)

    def test_global_redirect_sequence_stops_before_regional_request(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "Unity.pkg"
            url = "https://download.unity3d.com/Unity.pkg"
            hop = "https://cdn.unity.com/Unity.pkg"
            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=[
                mock.Mock(stdout=f"302\n{hop}"),
                mock.Mock(stdout="307\nhttps://Download.UnityChina.CN./Unity.pkg"),
            ]) as run:
                with self.assertRaisesRegex(ValueError, "unitychina.cn"):
                    unity_legacy_sdk.fetch_official_installer(url, out)
                self.assertEqual([c.args[0][-1] for c in run.call_args_list], [url, hop])
                for c in run.call_args_list:
                    self.assertNotIn("-L", c.args[0])
                    self.assertNotIn("--location", c.args[0])

    def test_declines_http_and_credential_redirects_before_request(self):
        for hop in ("http://cdn.unity.com/Unity.pkg", "https://user@cdn.unity.com/Unity.pkg"):
            with self.subTest(hop=hop), tempfile.TemporaryDirectory() as tmp:
                with mock.patch.object(unity_legacy_sdk.subprocess, "run",
                                       return_value=mock.Mock(stdout=f"302\n{hop}")) as run:
                    with self.assertRaisesRegex(ValueError, "HTTPS with no credentials"):
                        unity_legacy_sdk.fetch_official_installer(
                            "https://download.unity3d.com/Unity.pkg", Path(tmp) / "Unity.pkg"
                        )
                    run.assert_called_once()

    def test_bounds_redirect_loop(self):
        with tempfile.TemporaryDirectory() as tmp:
            url = "https://download.unity3d.com/Unity.pkg"
            with mock.patch.object(unity_legacy_sdk.subprocess, "run",
                                   return_value=mock.Mock(stdout=f"302\n{url}")) as run:
                with self.assertRaisesRegex(ValueError, "Too many redirects"):
                    unity_legacy_sdk.fetch_official_installer(url, Path(tmp) / "Unity.pkg")
                self.assertEqual(run.call_count, 11)

    def test_cached_download_accepts_matching_global_sri(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            payload = b"global-edition-binary"
            expected = "md5-" + base64.b64encode(hashlib.md5(payload).digest()).decode("ascii")
            url = "https://download.unity3d.com/download_unity/0da89fac8e79/MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-2021.3.45f1.pkg"

            def fake_curl(cmd, **kwargs):
                self.assertIn("--retry-all-errors", cmd)
                self.assertGreater(int(cmd[cmd.index("--retry") + 1]), 0)
                Path(cmd[cmd.index("--output") + 1]).write_bytes(payload)
                return mock.Mock(returncode=0, stdout="200\n", stderr="")

            with mock.patch.object(unity_legacy_sdk.subprocess, "run", side_effect=fake_curl):
                downloaded = unity_legacy_sdk.cached_download(cache, url, expected, release_fallback=True)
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
                    Path(cmd[cmd.index("--output") + 1]).write_bytes(b"regional")
                    return mock.Mock(stdout="302\nhttps://download.unitychina.cn/" + asset)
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
