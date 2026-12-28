"""Run the Android entry point with a toolchain probe instead of compiling an APK."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest
import zipfile


ROOT = Path(__file__).resolve().parents[2]


class AndroidConfigureOnlyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "scripts").mkdir()
        shutil.copy(ROOT / "build.sh", self.root / "build.sh")
        shutil.copy(ROOT / "scripts/build_android.sh", self.root / "scripts/build_android.sh")
        self.tools = self.root / "tools"
        self.tools.mkdir()
        self.log = self.root / "tool-commands"
        self.tool("cargo", "exit 0")
        self.tool("ninja", "exit 0")
        self.tool("cmake", 'printf "%s\\n" "$*" >> "$PROBE_LOG"\n'
                  'test "$1" = --preset\nexit "${PROBE_CONFIGURE_EXIT:-0}"')
        vcpkg = self.root / ".devtools/vcpkg"
        vcpkg.mkdir(parents=True)
        (vcpkg / ".vcpkg-root").touch()
        (vcpkg / "vcpkg").write_text("#!/bin/sh\nexit 0\n")
        (vcpkg / "vcpkg").chmod(0o755)
        ndk = self.root / "sdk/ndk/test"
        (ndk / "build/cmake").mkdir(parents=True)
        (ndk / "build/cmake/android.toolchain.cmake").touch()
        self.env = dict(os.environ, PATH=str(self.tools) + os.pathsep + os.environ["PATH"],
                        CARGO=str(self.tools / "cargo"), ANDROID_HOME=str(self.root / "sdk"),
                        ANDROID_NDK_HOME=str(ndk), PROBE_LOG=str(self.log),
                        AETHERKIRI_ENABLE_INTERNAL="OFF", AETHERKIRI_ENABLE_SOFTPAL_RUNTIME="OFF")
        for name in ("SKIP_ANDROID_VCPKG_INSTALL", "CMAKE_MAKE_PROGRAM",
                     "AETHERKIRI_WITH_INTERNAL", "AETHERKIRI_ENABLE_WA2",
                     "AETHERKIRI_LEAFTTT_DIR", "AETHERKIRI_ENABLE_RFVP", "AETHERKIRI_RFVP_DIR",
                     "AETHERKIRI_LUCA_DIR", "AETHERKIRI_ENABLE_LUCA"):
            self.env.pop(name, None)

    def tool(self, name, body):
        path = self.tools / name
        path.write_text("#!/bin/sh\nset -eu\n" + body + "\n")
        path.chmod(0o755)

    def run_configure(self, configuration):
        return subprocess.run(["bash", "build.sh", "android", configuration,
                               "--configure-only", "--jobs=4"], cwd=self.root,
                              env=self.env, text=True, capture_output=True)

    def test_full_build_checks_apk_export_prerequisites_before_configure(self):
        godot = self.tools / "godot"
        self.env["GODOT_BIN"] = str(godot)
        self.env["GODOT_TEMPLATE_DIR"] = str(self.root / "export-templates")
        for expected in ("requires Godot at", "requires android_debug.apk and android_release.apk"):
            with self.subTest(expected=expected):
                result = subprocess.run(["bash", "build.sh", "android", "debug"],
                                        cwd=self.root, env=self.env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(expected, result.stderr)
                self.assertFalse(self.log.exists())
                self.assertNotIn("Android build output:", result.stdout)
                self.tool("godot", "exit 0")

    def test_full_build_replaces_old_apk_only_after_a_valid_export(self):
        app = self.root / "apps/godot_app/android"
        (app / "build").mkdir(parents=True)
        (app / ".build_version").touch()
        (app / "build/build.gradle").touch()
        templates = self.root / "export-templates"
        templates.mkdir()
        for name in ("android_debug.apk", "android_release.apk"):
            (templates / name).touch()
        aar = Path("libs/debug/godot-lib.template_debug.aar")
        staged_aar = app / "build" / aar
        staged_aar.parent.mkdir(parents=True)
        staged_aar.write_bytes(b"previous host")
        with zipfile.ZipFile(templates / "android_source.zip", "w") as template:
            template.writestr(aar.as_posix(), b"stock host")
        shutil.copy(ROOT / "tools/stage_godot_guest.py", self.tools)
        for tool in ("stage_tyrano_android", "stage_renpy_android", "stage_mobile_window_android",
                     "stage_systemnnn_android", "stage_unity_android", "stage_android_runtime_libraries"):
            (self.tools / f"{tool}.py").touch()
        self.env.update(GODOT_BIN=str(self.tools / "godot"), GODOT_TEMPLATE_DIR=str(templates),
                        KEEP_ANDROID_DEBUG_SYMBOLS="1", AETHER_RENPY_RUNTIME_DIR=str(self.root))
        self.tool("cmake", "exit 0")
        output = self.root / "out/android/arm64-v8a/debug"
        ndk = Path(self.env["ANDROID_NDK_HOME"])
        for library in (output / "abi/libengine_api.so",
                        output / "bridge/godot_extension/libaether_kiri_godot.so",
                        output / "vcpkg_installed/arm64-android/lib/libSDL2.so",
                        ndk / "toolchains/llvm/prebuilt/test/lib/linux/aarch64/libomp.so"):
            library.parent.mkdir(parents=True, exist_ok=True)
            library.write_bytes(b"\x7fELFfixture")
        (output / "runtime-libraries-debug.txt").touch()
        old_apk = self.root / "out/godot/android/debug/Aether-debug.apk"
        old_apk.parent.mkdir(parents=True)
        old_apk.write_bytes(b"previous build")
        self.tool("godot", 'for arg do export_path="$arg"; done\n'
                  'if [ -n "${PROBE_APK:-}" ]; then cp "$PROBE_APK" "$export_path"; fi')

        def export():
            return subprocess.run(["bash", "build.sh", "android", "debug"], cwd=self.root,
                                  env=self.env, text=True, capture_output=True)

        result = export()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("did not produce a readable Android APK", result.stderr)
        self.assertEqual(old_apk.read_bytes(), b"previous build")
        self.assertEqual(list(old_apk.parent.glob(".aether-export.*")), [])

        fixture = self.root / "fixture.apk"
        self.env["PROBE_APK"] = str(fixture)
        with zipfile.ZipFile(fixture, "w") as apk:
            apk.writestr("AndroidManifest.xml", b"manifest")
        result = export()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("lib/arm64-v8a/libaether_kiri_godot.so", result.stderr)
        self.assertEqual(old_apk.read_bytes(), b"previous build")
        self.assertEqual(list(old_apk.parent.glob(".aether-export.*")), [])

        def write_apk(extension, *, rfvp_core=False):
            with zipfile.ZipFile(fixture, "w") as apk:
                apk.writestr("AndroidManifest.xml", b"manifest")
                apk.writestr("lib/arm64-v8a/libaether_kiri_godot.so", b"\x7fELF" + extension)
                if rfvp_core:
                    apk.writestr("lib/arm64-v8a/libaether_rfvp_android.so", b"\x7fELFfixture")
                for name in ("libengine_api.so", "libSDL2.so", "libomp.so"):
                    apk.writestr(f"lib/arm64-v8a/{name}", b"\x7fELFfixture")

        write_apk(b"fixture")
        result = export()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(str(old_apk), result.stdout)
        self.assertEqual(old_apk.read_bytes(), fixture.read_bytes())
        self.assertEqual(staged_aar.read_bytes(), b"stock host")
        self.assertEqual(list(old_apk.parent.glob(".aether-export.*")), [])

        self.env["AETHERKIRI_ENABLE_RFVP"] = "ON"
        previous = old_apk.read_bytes()
        provider = b"FVP (rfvp)\0rfvp Godot GPU Bridge\0"
        write_apk(provider)
        result = export()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("lib/arm64-v8a/libaether_rfvp_android.so", result.stderr)
        self.assertEqual(old_apk.read_bytes(), previous)

        write_apk(b"rfvp\0fvp-hcb\0", rfvp_core=True)
        result = export()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing the RFVP runtime", result.stderr)
        self.assertEqual(old_apk.read_bytes(), previous)

        write_apk(provider, rfvp_core=True)
        result = export()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(old_apk.read_bytes(), fixture.read_bytes())

    def configure_rust_fallback(self, *installed):
        self.env.pop("CARGO", None)
        rustup = self.root / "rustup"
        self.env["RUSTUP_HOME"] = str(rustup)
        self.env["PROBE_SYSROOT"] = str(self.root / "active-sysroot")
        self.tool("rustup", "exit 1")
        self.tool("rustc", 'printf "%s\n" "$PROBE_SYSROOT"')
        for name in installed:
            toolchain = rustup / "toolchains" / name
            (toolchain / "lib/rustlib/aarch64-linux-android").mkdir(parents=True)
            (toolchain / "bin").mkdir()
            cargo = toolchain / "bin/cargo"
            cargo.write_text("#!/bin/sh\nexit 0\n")
            cargo.chmod(0o755)

    def test_rust_fallback_uses_installed_nonstable_toolchain(self):
        self.configure_rust_fallback("1.92.0-local")
        result = self.run_configure("debug")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("1.92.0-local/bin", result.stdout)
        self.assertIn("Android arm64 Debug Config", self.log.read_text())

    def test_missing_rust_target_reports_how_to_install_it(self):
        self.configure_rust_fallback()
        result = self.run_configure("debug")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("rustup target add aarch64-linux-android", result.stderr)
        self.assertFalse(self.log.exists())

    def test_both_presets_prepare_dependencies_without_export_or_build(self):
        for configuration in ("release", "debug"):
            result = self.run_configure(configuration)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("configuration and dependencies are ready", result.stdout)
        calls = self.log.read_text().splitlines()
        self.assertEqual(len(calls), 2)
        self.assertIn("Android arm64 Release Config", calls[0])
        self.assertIn("Android arm64 Debug Config", calls[1])
        self.assertFalse((self.root / "apps").exists())
        self.assertFalse((self.root / "out").exists())

    def test_dependency_failure_is_not_reported_as_ready(self):
        self.env["PROBE_CONFIGURE_EXIT"] = "17"
        result = self.run_configure("release")
        self.assertEqual(result.returncode, 17)
        self.assertNotIn("dependencies are ready", result.stdout)

    def test_rfvp_android_checkout_and_override(self):
        self.env["AETHERKIRI_WITH_INTERNAL"] = "false"

        def check_config(checkout, expected):
            result = self.run_configure("release")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn(f"AETHERKIRI_ENABLE_RFVP={expected}", self.log.read_text())
            self.assertIn(f"AETHERKIRI_RFVP_DIR={checkout}", self.log.read_text())
            self.log.unlink()

        default = self.root.resolve() / "packages/rfvp"
        check_config(default, "OFF")
        self.env["AETHERKIRI_ENABLE_RFVP"] = "ON"
        check_config(default, "ON")
        self.env.pop("AETHERKIRI_ENABLE_RFVP")
        (default / "crates/rfvp").mkdir(parents=True)
        (default / "crates/rfvp/Cargo.toml").touch()
        check_config(default, "ON")
        custom = self.root / "local rfvp"
        default.rename(custom)
        self.env["AETHERKIRI_RFVP_DIR"] = str(custom)
        check_config(custom, "ON")
        self.env["AETHERKIRI_ENABLE_RFVP"] = "off"
        check_config(custom, "OFF")

    def test_luca_checkout_is_optional_and_respects_public_builds(self):
        def expect_luca(expected):
            result = self.run_configure("debug")
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn(f"AETHERKIRI_ENABLE_LUCA={expected}", self.log.read_text())
            self.log.unlink()

        package = self.root / "packages/AetherLuca"
        package.mkdir(parents=True)
        expect_luca("OFF")
        (package / "CMakeLists.txt").touch()
        expect_luca("ON")
        self.env["AETHERKIRI_WITH_INTERNAL"] = "false"
        expect_luca("OFF")
        self.env["AETHERKIRI_WITH_INTERNAL"] = "true"
        external = self.root / "other Luca checkout"
        package.rename(external)
        expect_luca("OFF")
        self.env["AETHERKIRI_LUCA_DIR"] = str(external)
        expect_luca("ON")
        self.env["AETHERKIRI_ENABLE_LUCA"] = "off"
        expect_luca("OFF")

    def test_public_build_disables_wa2_even_with_a_local_provider(self):
        package = self.root / "packages/AetherLeafTtt/cmake"
        package.mkdir(parents=True)
        (package / "AetherLeafTttConfig.cmake").touch()
        self.env["AETHERKIRI_WITH_INTERNAL"] = "false"
        result = self.run_configure("release")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("AETHERKIRI_ENABLE_WA2=OFF", self.log.read_text())

    def test_trusted_build_enables_wa2(self):
        self.env["AETHERKIRI_WITH_INTERNAL"] = "true"
        result = self.run_configure("release")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("AETHERKIRI_ENABLE_WA2=ON", self.log.read_text())

    def test_local_build_detects_provider_and_forwards_custom_directory(self):
        result = self.run_configure("release")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("AETHERKIRI_ENABLE_WA2=OFF", self.log.read_text())
        self.log.unlink()

        provider = self.root / "custom provider"
        (provider / "cmake").mkdir(parents=True)
        (provider / "cmake/AetherLeafTttConfig.cmake").touch()
        self.env["AETHERKIRI_LEAFTTT_DIR"] = str(provider)
        result = self.run_configure("release")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("AETHERKIRI_ENABLE_WA2=ON", self.log.read_text())
        self.assertIn(f"AETHERKIRI_LEAFTTT_DIR={provider}", self.log.read_text())

    def test_explicit_wa2_setting_overrides_ci_mode(self):
        for mode, setting, expected in (("true", "off", "OFF"), ("false", "yes", "ON")):
            with self.subTest(mode=mode, setting=setting):
                self.env["AETHERKIRI_WITH_INTERNAL"] = mode
                self.env["AETHERKIRI_ENABLE_WA2"] = setting
                result = self.run_configure("release")
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn(f"AETHERKIRI_ENABLE_WA2={expected}", self.log.read_text())
                self.log.unlink()

    def test_invalid_wa2_setting_fails_before_configure(self):
        self.env["AETHERKIRI_ENABLE_WA2"] = "invalid"
        result = self.run_configure("release")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("AETHERKIRI_ENABLE_WA2 must be ON/OFF or true/false", result.stderr)
        self.assertFalse(self.log.exists())


if __name__ == "__main__":
    unittest.main()
