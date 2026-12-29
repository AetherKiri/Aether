from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPO = Path(__file__).resolve().parents[2]
CMAKE = shutil.which("cmake")


@unittest.skipUnless(CMAKE, "CMake is required")
class RuntimeSelectionTests(unittest.TestCase):
    def check_runtime(self, runtime, enabled, *definitions):
        with tempfile.TemporaryDirectory(prefix="aether-runtime-selection-") as directory:
            script = Path(directory) / "check.cmake"
            script.write_text(
                'cmake_minimum_required(VERSION 3.28)\n'
                f'include("{(REPO / "cmake/AetherKiriRuntimes.cmake").as_posix()}")\n'
                f'if(NOT DEFINED AETHERKIRI_ENABLE_{runtime})\n'
                f'  message(FATAL_ERROR "{runtime} selection option is missing")\n'
                'endif()\n'
                f'message(STATUS "SELECTED=${{AETHERKIRI_ENABLE_{runtime}}}")\n',
                encoding="utf-8",
            )
            result = subprocess.run(
                [CMAKE, *definitions, "-P", str(script)],
                capture_output=True, text=True,
            )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"SELECTED={'ON' if enabled else 'OFF'}", result.stdout)
        inventory = next(
            line.split("Enabled runtimes: ", 1)[1]
            for line in result.stdout.splitlines() if "Enabled runtimes: " in line
        )
        self.assertEqual(runtime in inventory.split(";"), enabled)

    def test_qlie_does_not_require_krkr2(self):
        self.check_runtime("QLIE", True, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
                           "-DAETHERKIRI_ENABLE_QLIE=ON", "-DBUILD_ENGINE_API=ON",
                           "-DBUILD_GODOT_EXTENSION=ON")

    def test_missing_host_diagnostics(self):
        selection = REPO / "cmake/AetherKiriRuntimes.cmake"
        for runtime, missing in [
            ("ARTEMIS_RUNTIME", "AETHERKIRI_ENABLE_KRKR2"),
            ("CATSYSTEM2", "AETHERKIRI_ENABLE_KRKR2"),
            ("NEXAS", "AETHERKIRI_ENABLE_KRKR2"),
            ("NEXAS", "BUILD_GODOT_EXTENSION"),
            ("QLIE", "BUILD_ENGINE_API"),
        ]:
            with self.subTest(runtime=runtime, missing=missing):
                result = subprocess.run(
                    [CMAKE, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
                     "-DAETHERKIRI_ENABLE_KRKR2=ON", "-DBUILD_GODOT_EXTENSION=ON",
                     "-DBUILD_ENGINE_API=ON", f"-DAETHERKIRI_ENABLE_{runtime}=ON",
                     f"-D{missing}=OFF", "-P", str(selection)],
                    capture_output=True, text=True,
                )
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"{missing}=ON", result.stderr)
                self.assertIn(f"AETHERKIRI_ENABLE_{runtime}=OFF", result.stderr)

    def test_luca_is_opt_in_without_krkr2(self):
        self.check_runtime("LUCA", False)
        self.check_runtime("LUCA", True, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
                           "-DAETHERKIRI_ENABLE_LUCA=ON", "-DAETHERKIRI_ENABLE_KRKR2=OFF")

    def test_cmvs_enabled_by_default_on_product_platforms(self):
        for platform in ["Darwin", "iOS", "Android", "Linux"]:
            with self.subTest(platform=platform):
                self.check_runtime("CMVS", True, f"-DCMAKE_SYSTEM_NAME={platform}")

    def test_livemaker_uses_initialized_native_checkout(self):
        with tempfile.TemporaryDirectory() as directory:
            project = Path(directory) / "aether_runtime/AetherLiveMaker.Host.csproj"
            checkout = f"-DAETHERKIRI_LIVEMAKER_DIR={directory}"
            self.check_runtime("LIVEMAKER", False, checkout)
            project.parent.mkdir()
            project.touch()
            self.check_runtime("LIVEMAKER", True, checkout)
            self.check_runtime("LIVEMAKER", False, checkout, "-DWEB=ON")
            self.check_runtime("LIVEMAKER", False, checkout, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF")
            self.check_runtime("LIVEMAKER", False, checkout, "-DAETHERKIRI_ENABLE_LIVEMAKER=OFF")
            self.check_runtime("LIVEMAKER", True, checkout, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
                               "-DAETHERKIRI_ENABLE_LIVEMAKER=ON")

    def test_exhibit_selection(self):
        for platform in ("Darwin", "iOS", "Android", "Linux", "Windows", "Emscripten"):
            with self.subTest(platform=platform):
                self.check_runtime("EXHIBIT", True, f"-DCMAKE_SYSTEM_NAME={platform}")
        self.check_runtime("EXHIBIT", False, "-DAETHERKIRI_ENABLE_EXHIBIT=OFF")
        self.check_runtime("EXHIBIT", False, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF")
        self.check_runtime("EXHIBIT", True, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
                           "-DAETHERKIRI_ENABLE_EXHIBIT=ON")

    def test_nexas_app_cache_can_be_reused_for_standalone_tests(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            package = root / "packages/AetherNeXAS/cmake"
            package.mkdir(parents=True)
            (package / "AetherNeXASConfig.cmake").touch()
            (root / "CMakeLists.txt").write_text(
                'cmake_minimum_required(VERSION 3.28)\n'
                'project(selection NONE)\n'
                f'include("{(REPO / "cmake/AetherKiriRuntimes.cmake").as_posix()}")\n',
                encoding="utf-8",
            )
            build = root / "build"
            for host, flags in [("ON", []), ("OFF", ["-U", "AETHERKIRI_ENABLE_NEXAS"]),
                                ("ON", ["-DAETHERKIRI_ENABLE_NEXAS=ON"])]:
                result = subprocess.run(
                    [CMAKE, "-S", str(root), "-B", str(build),
                     f"-DBUILD_ENGINE_API={host}", f"-DBUILD_GODOT_EXTENSION={host}", *flags],
                    capture_output=True, text=True,
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertIn(f"AETHERKIRI_ENABLE_NEXAS:BOOL={host}",
                              (build / "CMakeCache.txt").read_text(encoding="utf-8").splitlines())

    def test_explicit_disable_is_preserved(self):
        self.check_runtime("CMVS", False, "-DAETHERKIRI_ENABLE_CMVS=OFF")

    def test_selective_build_can_disable_all_runtimes(self):
        self.check_runtime("CMVS", False, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF")

    def test_selective_build_can_enable_cmvs(self):
        self.check_runtime("CMVS", True, "-DAETHERKIRI_RUNTIMES_DEFAULT=OFF",
                        "-DAETHERKIRI_ENABLE_CMVS=ON")


if __name__ == "__main__":
    unittest.main()
