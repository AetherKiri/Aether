from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[2] / ".github/scripts/clean-apple-build-intermediates.py"


class AppleBuildCleanupTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()

    def write(self, relative):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(b"fixture")
        return path

    def run_cleanup(self, stage):
        return subprocess.run([sys.executable, str(SCRIPT), stage], cwd=self.root,
                              capture_output=True, text=True)

    def test_release_cleanup_preserves_exports_sources_and_other_builds(self):
        for platform, artifact in (("ios", "Aether-Release-Unsigned.ipa"),
                                   ("macos", "Aether.app/Contents/MacOS/Aether")):
            with self.subTest(platform=platform):
                retained = [self.write(path) for path in (
                    f"out/godot/{platform}/release/{artifact}",
                    f"out/godot/{platform}/release/Aether.xcodeproj/project.pbxproj",
                    f"out/{platform}/debug/object.o",
                    f"out/{platform}/release/vcpkg_installed/include/dependency.h",
                    f"out/{platform}/release/vcpkg_installed/lib/dependency.a",
                    f"apps/godot_app/bin/{platform}/release/runtime.a",
                    ".devtools/vcpkg/downloads/source.tar.gz",
                    ".devtools/vcpkg/installed/lib/dependency.a",
                    "packages/runtime/source.cpp",
                )]
                discarded = [self.write(path) for path in (
                    f"out/{platform}/release/bridge/runtime.a",
                    ".devtools/vcpkg/buildtrees/library/object.o",
                    ".devtools/vcpkg/packages/library/package.a",
                )]
                for _ in range(2):
                    result = self.run_cleanup(f"{platform}-release")
                    self.assertEqual(result.returncode, 0, result.stderr)
                for path in retained:
                    self.assertEqual(path.read_bytes(), b"fixture")
                for path in discarded:
                    self.assertFalse(path.exists())

    def test_macos_debug_retains_dependencies_for_fresh_test_build(self):
        artifact = self.write("out/godot/macos/debug/Aether.app/Contents/MacOS/Aether")
        installed = self.write(".devtools/vcpkg/installed/lib/dependency.a")
        intermediate = self.write("out/macos/debug/bridge/runtime.a")
        cache = self.write("out/macos/debug/CMakeCache.txt")
        dependencies = self.root / "out/macos/debug/vcpkg_installed"
        dependencies.symlink_to(installed.parents[1], target_is_directory=True)
        result = self.run_cleanup("macos-debug")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(dependencies.is_symlink())
        self.assertEqual((dependencies / "lib/dependency.a").read_bytes(), b"fixture")
        self.assertEqual(artifact.read_bytes(), b"fixture")
        self.assertFalse(intermediate.exists())
        self.assertFalse(cache.exists())

    def test_missing_export_prevents_any_cleanup(self):
        intermediate = self.write("out/ios/release/bridge/runtime.a")
        cache = self.write(".devtools/vcpkg/buildtrees/library/object.o")
        result = self.run_cleanup("ios-release")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(intermediate.read_bytes(), b"fixture")
        self.assertEqual(cache.read_bytes(), b"fixture")

    def test_ios_debug_objects_are_freed_after_staging_before_sdl_isolation(self):
        script = (SCRIPT.parents[2] / "scripts/build_ios.sh").read_text()
        cleanup = script.index("clean-apple-build-intermediates.py ios-debug-preexport")
        self.assertLess(script.index('combine_ios_static_extension "$GODOT_BIN_DIR/'), cleanup)
        self.assertLess(cleanup, script.index('isolate_ios_runtime_sdl "$GODOT_BIN_DIR"'))
        self.assertLess(cleanup, script.index('tools/stage_godot_guest.py"'))

    def test_ios_debug_preexport_keeps_archives_and_rejects_unstaged_builds(self):
        obj = self.write("out/ios/debug/bridge/runtime/CMakeFiles/runtime.dir/object.o")
        archive = self.write("out/ios/debug/bridge/godot_extension/libaether_kiri_godot.a")
        self.assertNotEqual(self.run_cleanup("ios-debug-preexport").returncode, 0)
        self.assertTrue(obj.exists())
        staged = self.write("apps/godot_app/bin/ios/debug/libaether_kiri_godot.a")
        staged.write_bytes(b"")
        self.assertNotEqual(self.run_cleanup("ios-debug-preexport").returncode, 0)
        self.assertTrue(obj.exists())
        staged.write_bytes(b"archive")
        for _ in range(2):
            result = self.run_cleanup("ios-debug-preexport")
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(obj.exists())
        self.assertTrue(archive.exists())
        self.assertTrue(staged.exists())

    def test_ios_debug_preexport_rejects_redirected_objects(self):
        self.write("apps/godot_app/bin/ios/debug/libaether_kiri_godot.a")
        retained = self.write("out/ios/debug/bridge/CMakeFiles/runtime.dir/test.o")
        outside = self.write("protected/object.o")
        (retained.parent.parent / "other.dir").symlink_to(outside.parent, target_is_directory=True)
        self.assertNotEqual(self.run_cleanup("ios-debug-preexport").returncode, 0)
        self.assertTrue(retained.exists())
        self.assertTrue(outside.exists())

    def test_ios_debug_prelink_precedes_host_build_and_unity_staging(self):
        script = (SCRIPT.parents[2] / "scripts/build_ios.sh").read_text()
        cleanup = script.index("clean-apple-build-intermediates.py ios-debug-prelink")
        self.assertLess(script.index('stage_force_load_plugin_archives "$PROJECT_ROOT/out/godot/ios/'), cleanup)
        self.assertLess(cleanup, script.index('tools/stage_godot_guest.py" --platform ios'))
        self.assertLess(cleanup, script.index('tools/stage_aether_unity.py" --ios-project'))

    def test_ios_debug_prelink_releases_only_completed_intermediates(self):
        retained = [self.write(path) for path in (
            "out/godot/ios/debug/Aether.xcodeproj/project.pbxproj",
            "out/godot/ios/debug/Aether/bin/ios/debug/libaether_kiri_godot.a",
            "out/godot/ios/release/Aether-Release-Unsigned.ipa",
            "out/godot/ios/release/Aether-App-Store.ipa",
            "out/ios/debug/CMakeCache.txt",
            "out/ios/debug/compile_commands.json",
            "out/ios/debug/bridge/rfvp_runtime/libaether_rfvp_runtime.a",
            "out/ios/debug/bridge/rfvp_runtime/prepared/Cargo.toml",
            "out/ios/release/siglus-rs-target/release/libgame_launcher.a",
            "out/ios/debug/vcpkg_installed/lib/CMakeFiles/thirdparty.dir/keep.o",
            "out/ios/release/bridge/CMakeFiles/runtime.dir/keep.o",
        )]
        discarded = [self.write(path) for path in (
            "out/ios/debug/bridge/godot_extension/libaether_kiri_godot.a",
            "out/ios/debug/bridge/godot_extension/libaether_kiri_godot_merged.a",
            "out/ios/debug/bridge/runtime/CMakeFiles/runtime.dir/object.o",
            "apps/godot_app/bin/ios/debug/libaether_kiri_godot.a",
            "out/ios/debug/packages/engine/CMakeFiles/engine.dir/src/main.cpp.o",
        )]
        for _ in range(2):
            result = self.run_cleanup("ios-debug-prelink")
            self.assertEqual(result.returncode, 0, result.stderr)
        for path in retained:
            self.assertEqual(path.read_bytes(), b"fixture")
        for path in discarded:
            self.assertFalse(path.exists())

    def test_ios_debug_cargo_cleanup_waits_for_staging(self):
        rust = self.write("out/ios/debug/siglus-rs-target/aarch64-apple-ios/debug/libgame_launcher.a")
        rfvp = self.write("out/ios/debug/bridge/rfvp_runtime/prepared/target/aarch64-apple-ios/debug/librfvp.a")
        manifest = self.write("out/ios/debug/bridge/rfvp_runtime/prepared/Cargo.toml")
        self.assertNotEqual(self.run_cleanup("ios-debug-preexport").returncode, 0)
        self.assertTrue(rust.exists())
        self.assertTrue(rfvp.exists())
        staged = self.write("apps/godot_app/bin/ios/debug/libaether_kiri_godot.a")
        for _ in range(2):
            result = self.run_cleanup("ios-debug-preexport")
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(rust.exists())
        self.assertFalse(rfvp.exists())
        self.assertTrue(staged.exists())
        self.assertTrue(manifest.exists())

    def test_ios_debug_cargo_cleanup_rejects_redirects_before_removing_anything(self):
        rust = self.write("out/ios/debug/siglus-rs-target/debug/libgame_launcher.a")
        staged = self.write("apps/godot_app/bin/ios/debug/libaether_kiri_godot.a")
        protected = self.write("protected/librfvp.a")
        target = self.root / "out/ios/debug/bridge/rfvp_runtime/prepared/target"
        target.parent.mkdir(parents=True)
        target.symlink_to(protected.parent, target_is_directory=True)
        self.assertNotEqual(self.run_cleanup("ios-debug-preexport").returncode, 0)
        for path in (rust, staged, protected):
            self.assertEqual(path.read_bytes(), b"fixture")

    def test_ios_debug_prelink_only_removes_an_independent_staging_file(self):
        self.write("out/godot/ios/debug/Aether.xcodeproj/project.pbxproj")
        built = self.write("out/ios/debug/bridge/godot_extension/libaether_kiri_godot.a")
        staged = self.write("apps/godot_app/bin/ios/debug/libaether_kiri_godot.a")
        exported = self.root / "out/godot/ios/debug/Aether/bin/ios/debug/libaether_kiri_godot.a"
        exported.parent.mkdir(parents=True)
        exported.symlink_to(staged)
        self.assertNotEqual(self.run_cleanup("ios-debug-prelink").returncode, 0)
        self.assertTrue(staged.exists())
        exported.unlink()
        exported.write_bytes(b"archive")
        staged.unlink()
        staged.symlink_to(exported)
        self.assertNotEqual(self.run_cleanup("ios-debug-prelink").returncode, 0)
        staged.unlink()
        staged.mkdir()
        self.assertNotEqual(self.run_cleanup("ios-debug-prelink").returncode, 0)
        self.assertTrue(built.exists())
        self.assertTrue(exported.exists())

    def test_ios_debug_prelink_requires_independent_export_and_safe_targets(self):
        self.write("out/godot/ios/debug/Aether.xcodeproj/project.pbxproj")
        built = self.write("out/ios/debug/bridge/godot_extension/libaether_kiri_godot.a")
        exported = self.write("out/godot/ios/debug/Aether/bin/ios/debug/libaether_kiri_godot.a")
        exported.write_bytes(b"")
        self.assertNotEqual(self.run_cleanup("ios-debug-prelink").returncode, 0)
        exported.unlink()
        exported.symlink_to(built)
        self.assertNotEqual(self.run_cleanup("ios-debug-prelink").returncode, 0)
        exported.unlink()
        exported.write_bytes(b"export")
        outside = self.write("protected/object.o")
        redirected = built.parent / "CMakeFiles/runtime.dir"
        redirected.parent.mkdir()
        redirected.symlink_to(outside.parent, target_is_directory=True)
        self.assertNotEqual(self.run_cleanup("ios-debug-prelink").returncode, 0)
        self.assertEqual(built.read_bytes(), b"fixture")
        self.assertEqual(outside.read_bytes(), b"fixture")

    def test_macos_debug_retains_regular_dependency_install(self):
        self.write("out/godot/macos/debug/Aether.app/Contents/MacOS/Aether")
        installed = self.write("out/macos/debug/vcpkg_installed/lib/dependency.a")
        intermediate = self.write("out/macos/debug/bridge/runtime.a")
        result = self.run_cleanup("macos-debug")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(installed.read_bytes(), b"fixture")
        self.assertFalse(intermediate.exists())

    def test_redirected_cache_prevents_partial_cleanup(self):
        self.write("out/godot/ios/release/Aether-Release-Unsigned.ipa")
        intermediate = self.write("out/ios/release/bridge/runtime.a")
        protected = self.write("protected/object.o")
        cache = self.root / ".devtools/vcpkg/buildtrees"
        cache.parent.mkdir(parents=True)
        cache.symlink_to(protected.parent, target_is_directory=True)
        result = self.run_cleanup("ios-release")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(intermediate.read_bytes(), b"fixture")
        self.assertEqual(protected.read_bytes(), b"fixture")


if __name__ == "__main__":
    unittest.main()
