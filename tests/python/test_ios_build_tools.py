import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import textwrap
import unittest
import zipfile


REPO = Path(__file__).resolve().parents[2]


@unittest.skipUnless(shutil.which("bash") and shutil.which("unzip"), "requires bash and unzip")
class IOSBuildToolsTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="aether ios tools ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.downloads = self.root / "downloads"
        self.downloads.mkdir()
        self.fixtures = self.root / "fixtures"
        self.fixtures.mkdir()
        with zipfile.ZipFile(self.fixtures / "editor.zip", "w") as archive:
            archive.writestr("Godot.app/Contents/MacOS/Godot", "#!/bin/sh\nexit 0\n")
        ios = io.BytesIO()
        with zipfile.ZipFile(ios, "w") as archive:
            archive.writestr("libgodot.ios.debug.xcframework/library.a", b"iOS template")
        self.ios = ios.getvalue()
        self.write_templates(self.ios)
        tools = self.root / "tools"
        tools.mkdir()
        curl = tools / "curl"
        curl.write_text("""#!/usr/bin/env python3
import os, pathlib, shutil, sys
args = sys.argv[1:]
source = 'templates.tpz' if 'export_templates' in args[-1] else 'editor.zip'
shutil.copyfile(pathlib.Path(os.environ['GODOT_TEST_FIXTURES']) / source,
                args[args.index('-o') + 1])
""")
        curl.chmod(0o755)
        self.env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"],
                        RUNNER_TEMP=str(self.downloads), GITHUB_WORKSPACE=str(self.root),
                        GITHUB_ENV=str(self.root / "github-env"), GODOT_RELEASE="4.7.2-stable",
                        GODOT_TEMPLATE_VERSION="4.7.2.stable", GODOT_TEST_HOME=str(self.root),
                        GODOT_TEST_FIXTURES=str(self.fixtures))
        self.installed = self.root / "Library/Application Support/Godot/export_templates/4.7.2.stable"

    def write_templates(self, ios):
        with zipfile.ZipFile(self.fixtures / "templates.tpz", "w") as archive:
            archive.writestr("templates/linux_debug.x86_64", b"unused Linux template")
            archive.writestr("templates/android_debug.apk", b"unused Android template")
            archive.writestr("templates/macos.zip", b"unused macOS template")
            if ios is not None:
                archive.writestr("templates/ios.zip", ios)

    def install(self):
        workflow = (REPO / ".github/workflows/build.yml").read_text()
        ios_job = workflow.split("  ios:\n", 1)[1].split("\n  macos:", 1)[0]
        step = ios_job.split("      - name: Install Godot export tools\n", 1)[1]
        script = textwrap.dedent(step.split("        run: |\n", 1)[1].split("\n      - name:", 1)[0])
        # Execute the production step, redirecting only its install location.
        script = script.replace("${HOME}", "${GODOT_TEST_HOME}")
        return subprocess.run(["bash", "-c", script], cwd=self.root, env=self.env,
                              capture_output=True, text=True)

    def test_installs_only_ios_and_removes_downloads_before_native_build(self):
        result = self.install()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([path.name for path in self.installed.iterdir()], ["ios.zip"])
        self.assertEqual((self.installed / "ios.zip").read_bytes(), self.ios)
        self.assertEqual(list(self.downloads.iterdir()), [])
        self.assertTrue(os.access(self.root / ".godot/Godot.app/Contents/MacOS/Godot", os.X_OK))
        self.assertIn(f"GODOT_EXPORT_TEMPLATE={self.installed}/ios.zip\n",
                      (self.root / "github-env").read_text())

    def test_missing_ios_template_stops_installation(self):
        self.write_templates(None)
        result = self.install()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.root / "github-env").exists())

    def test_corrupt_ios_template_stops_installation(self):
        self.write_templates(b"not a zip archive")
        result = self.install()
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.root / "github-env").exists())


@unittest.skipUnless(shutil.which("bash") and shutil.which("cmake"), "requires bash and cmake")
class FlutterAppleShaderDependencyTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="aether flutter ios ")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        app = self.root / "apps/flutter_app"
        app.mkdir(parents=True)
        self.ios_script = app / "build_ios.sh"
        self.macos_script = app / "build_macos.sh"
        for script in (self.ios_script, self.macos_script):
            shutil.copyfile(REPO / "apps/flutter_app" / script.name, script)
        probe = "native/apple/probe_private_frame_effects.cmake"
        (app / probe).parent.mkdir(parents=True)
        shutil.copyfile(REPO / "apps/flutter_app" / probe, app / probe)

        self.package = self.root / "packages/AetherInternal"
        for runtime in ("bgi", "kaguya", "escude", "systemc", "yuris"):
            project = self.package / f"src/{runtime}_runtime/CMakeLists.txt"
            project.parent.mkdir(parents=True)
            project.touch()
        emote = self.package / "third_party/emote_sdk/lib/ios/x86_64-simulator/libemotedriver.a"
        emote.parent.mkdir(parents=True)
        emote.touch()
        self.package_config = self.package / "cmake/AetherInternalConfig.cmake"
        self.package_config.parent.mkdir()

        tools = self.root / "tools"
        tools.mkdir()
        vcpkg = tools / "vcpkg"
        vcpkg.write_text("""#!/usr/bin/env bash
set -eu
[[ "$1" == install && "$3" == --triplet ]]
printf '%s\n' "$@" > "$AETHER_QA_RECEIPTS/$4"
if [[ "$4" != arm64-ios-simulator-flutter ]]; then exit 71; fi
""")
        vcpkg.chmod(0o755)
        cmake = tools / "cmake"
        cmake.write_text("""#!/usr/bin/env bash
set -eu
if [[ "$3" == -P ]]; then exec "$AETHER_QA_CMAKE" "$@"; fi
if [[ "${AETHER_QA_STOP_AFTER_CONFIGURE:-}" == YES ]]; then
    printf '%s\n' "$@" > "$AETHER_QA_RECEIPTS/configure"
    exit 71
fi
if [[ "$1" == --build ]]; then
    mkdir -p "$2"
    : > "$2/entisgls-runtime-path.txt"
fi
""")
        cmake.chmod(0o755)
        self.env = dict(PATH=str(tools) + os.pathsep + os.environ["PATH"],
                        VCPKG_ROOT=str(tools), AETHER_QA_RECEIPTS=str(self.root),
                        AETHER_QA_CMAKE=shutil.which("cmake"))

    def write_package_config(self, hook):
        if self.package_config.exists():
            self.package_config.unlink()
        if hook:
            self.package_config.write_text(
                f"message(STATUS \"Private package loaded\")\nfunction({hook})\nendfunction()\n"
            )

    def verify_dependency_plan(self, *, simulator=False, hook=None, expected, **env):
        self.write_package_config(hook)
        result = subprocess.run(
            ["bash", str(self.ios_script), "--simulator" if simulator else "--release"],
            env=dict(self.env, **env), capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 71, result.stdout + result.stderr)
        for triplet, required in expected.items():
            ports = (self.root / triplet).read_text().splitlines()
            self.assertEqual("glslang" in ports, required)
            self.assertEqual("spirv-cross" in ports, required)

    def test_private_provider_only_stages_shader_dependencies(self):
        for runtime in ("BGI", "KAGUYA", "ESCUDE", "SYSTEMC", "YURIS"):
            with self.subTest(runtime=runtime):
                self.verify_dependency_plan(
                    hook="aetherinternal_extend_neural_frame_effects",
                    expected={"arm64-ios-flutter": True},
                    **{f"AETHERKIRI_ENABLE_{runtime}": "ON"},
                )

    def test_private_package_hook_and_slice_gate(self):
        self.verify_dependency_plan(
            hook="aetherinternal_extend_native_frame_effects", simulator=True,
            expected={"arm64-ios-simulator-flutter": False, "x64-ios-simulator-flutter": True},
            AETHERKIRI_ENABLE_CATSYSTEM2="ON",
        )

    def test_public_and_old_private_builds_keep_minimal_dependencies(self):
        self.verify_dependency_plan(hook="aetherinternal_extend_neural_frame_effects",
                                    expected={"arm64-ios-flutter": False})
        for hook in (None, "aetherinternal_extend_fixed_frame_effects"):
            with self.subTest(hook=hook):
                self.verify_dependency_plan(hook=hook, expected={"arm64-ios-flutter": False},
                                            AETHERKIRI_ENABLE_BGI="ON")

    def test_explicit_fragments_keep_shader_dependencies_without_private_package(self):
        self.verify_dependency_plan(expected={"arm64-ios-flutter": True},
                                    BUILD_NATIVE_HOST_METAL_PROVIDER_FRAGMENTS="ON")

    def test_macos_selects_manifest_feature_for_private_provider(self):
        self.write_package_config("aetherinternal_extend_neural_frame_effects")
        for options, use_feature in (
            ({}, False),
            ({"AETHERKIRI_ENABLE_SYSTEMC": "ON"}, True),
            ({"AETHERKIRI_ENABLE_SYSTEMC": "ON", "VCPKG_INSTALLED_DIR": str(self.root / "deps")}, False),
        ):
            with self.subTest(options=options):
                result = subprocess.run(
                    ["bash", str(self.macos_script)],
                    env=dict(self.env, AETHER_QA_STOP_AFTER_CONFIGURE="YES", **options),
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 71, result.stdout + result.stderr)
                args = (self.root / "configure").read_text().splitlines()
                setting = "ON" if use_feature else "OFF"
                self.assertIn(f"-DAETHERKIRI_NATIVE_FRAME_EFFECTS_SHADER_DEPENDENCIES={setting}", args)
                self.assertFalse(any(arg.startswith("-DVCPKG_MANIFEST_FEATURES=") for arg in args))
                self.assertEqual("-DVCPKG_MANIFEST_INSTALL=OFF" in args,
                                 "VCPKG_INSTALLED_DIR" in options)

    def test_macos_manifest_feature_changes_in_same_cache(self):
        root_cmake = (REPO / "CMakeLists.txt").read_text()
        rules = root_cmake[root_cmake.index("option(BUILD_NATIVE_HOST_ADVHD"):
                           root_cmake.index("project(AetherKiri)")]
        (self.root / "CMakeLists.txt").write_text(
            "cmake_minimum_required(VERSION 3.28)\n"
            "set(CMAKE_HOST_SYSTEM_NAME Darwin)\n"
            f"{rules}\n"
            "message(STATUS \"features=${VCPKG_MANIFEST_FEATURES}\")\n"
            "project(ManifestFeatureProbe NONE)\n"
        )
        base = [shutil.which("cmake"), "-S", str(self.root), "-B", str(self.root / "build"),
                "-DBUILD_NATIVE_HOST=ON", "-DBUILD_FLUTTER_MACOS_HOST=ON", "-DBUILD_GODOT_EXTENSION=OFF"]
        first = subprocess.run(base + ["-DVCPKG_MANIFEST_FEATURES=caller-feature",
                                       "-DAETHERKIRI_NATIVE_FRAME_EFFECTS_SHADER_DEPENDENCIES=ON"],
                               env=self.env, capture_output=True, text=True)
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        self.assertIn("-- features=caller-feature;metal-provider-fragments\n", first.stdout)
        second = subprocess.run(base + ["-DAETHERKIRI_NATIVE_FRAME_EFFECTS_SHADER_DEPENDENCIES=OFF"],
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertIn("-- features=caller-feature\n", second.stdout)

    def test_apple_builds_select_n2system_checkout(self):
        for script, flags in ((self.macos_script, []), (self.ios_script, ["--simulator"])):
            for provider in (self.root / "alternate N2System", None):
                with self.subTest(script=script.name, provider=provider):
                    env = dict(self.env, AETHER_QA_STOP_AFTER_CONFIGURE="YES", AETHERKIRI_ENABLE_N2SYSTEM="ON")
                    if provider:
                        env["AETHERKIRI_N2SYSTEM_DIR"] = str(provider)
                    result = subprocess.run(["bash", str(script), *flags], env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 71, result.stdout + result.stderr)
                    args = (self.root / "configure").read_text().splitlines()
                    expected = provider or self.root / "packages/AetherN2System"
                    self.assertIn(f"-DAETHERKIRI_N2SYSTEM_DIR={expected}", args)


@unittest.skipUnless(shutil.which("bash"), "requires bash")
class IOSSDLArchiveTests(unittest.TestCase):
    def stage(self, root, build_type, triplet):
        # Run the production staging and isolation functions, recording the
        # source passed to the LLVM wrapper without needing Apple tools.
        script = (REPO / "scripts/build_ios.sh").read_text()
        start = script.index("\nios_vcpkg_library_dir() {")
        end = script.index("\ncombine_ios_static_extension() {", start)
        stage_start = script.index("\nstage_force_load_plugin_archives() {")
        stage_end = script.index("\nverify_exported_simulator_template_arch() {", stage_start)
        invocation = r"""
set -euo pipefail
PROJECT_ROOT="$1"
CMAKE_BUILD_DIR="$2"
BUILD_TYPE_LOWER="$3"
VCPKG_TRIPLET_DIR="$4"
FORCE_LOAD_PLUGIN_SOURCES=("absent-optional-plugin.a")
llvm-objcopy() { :; }
python3() { printf '%s\n' "$@"; }
"""
        return subprocess.run(
            ["bash", "-c", invocation + script[start:end] + script[stage_start:stage_end] + """
IOS_SDL2_ARCHIVE="$(resolve_ios_sdl2_archive "$VCPKG_TRIPLET_DIR")"
stage_force_load_plugin_archives "$CMAKE_BUILD_DIR/staged"
isolate_ios_runtime_sdl "$CMAKE_BUILD_DIR/staged"
""", "ios-sdl-test", str(REPO), str(root), build_type, triplet],
            capture_output=True, text=True,
        )

    def test_staging_and_isolation_use_same_sdl2_source(self):
        for build_type, triplet, debug_archives, selected in [
            ("debug", "arm64-ios", ("libSDL2d.a",), "debug/lib/libSDL2d.a"),
            ("debug", "arm64-ios-simulator", ("libSDL2.a",), "debug/lib/libSDL2.a"),
            ("debug", "x64-ios-simulator", (), "lib/libSDL2.a"),
            ("release", "arm64-ios", ("libSDL2d.a",), "lib/libSDL2.a"),
        ]:
            with self.subTest(build_type=build_type, triplet=triplet), \
                    tempfile.TemporaryDirectory(prefix="aether ios sdl ") as temporary:
                root = Path(temporary)
                installed = root / "vcpkg_installed" / triplet
                names = ["lib/libSDL2.a", *(f"debug/lib/{name}" for name in debug_archives)]
                for name in names:
                    archive = installed / name
                    archive.parent.mkdir(parents=True, exist_ok=True)
                    archive.write_text(name)
                result = self.stage(root, build_type, triplet)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                staged = root / "staged"
                self.assertEqual(list(staged.iterdir()), [staged / "libSDL2.a"])
                self.assertEqual((staged / "libSDL2.a").read_text(), selected)
                self.assertEqual(result.stdout.splitlines(), [
                    str(REPO / "tools/isolate_ios_sdl.py"),
                    "--sdl-archive", str(installed / selected),
                    "--directory", str(staged),
                ])

    def test_missing_sdl2_reports_selected_library_directory(self):
        with tempfile.TemporaryDirectory(prefix="aether ios sdl ") as temporary:
            root = Path(temporary)
            lib_dir = root / "vcpkg_installed/arm64-ios/debug/lib"
            lib_dir.mkdir(parents=True)
            (lib_dir / "libSDL2maind.a").touch()
            release_dir = lib_dir.parent.parent / "lib"
            release_dir.mkdir()
            (release_dir / "libSDL2.a").touch()
            result = self.stage(root, "debug", "arm64-ios")
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("missing SDL2 static archive", result.stderr)
            self.assertIn(str(lib_dir), result.stderr)
            self.assertFalse((root / "staged").exists())


if __name__ == "__main__":
    unittest.main()
