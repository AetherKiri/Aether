"""Exercise the shared Bash job detector without running a platform build."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "scripts/build_jobs.sh"


class BuildJobsTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(os.environ)
        self.env.pop("JOBS", None)

    def run_detector(self, mocks="", command="aether_build_jobs", **env):
        return subprocess.run(
            ["bash", "-euo", "pipefail", "-c", f'source "$1"\n{mocks}\n{command}',
             "bash", str(HELPER)],
            env=dict(self.env, **env), text=True, capture_output=True,
        )

    def assert_jobs(self, expected, mocks="", **env):
        result = self.run_detector(mocks, **env)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(expected))

    def test_macos_cpu_and_memory_cap(self):
        self.assert_jobs(17, """uname() { echo Darwin; }
sysctl() {
    case "$2" in
        hw.logicalcpu) echo 20 ;;
        hw.memsize) echo 38654705664 ;;
    esac
}""")

    def test_linux_affinity_wins_when_memory_is_sufficient(self):
        self.assert_jobs(6, """uname() { echo Linux; }
nproc() {
    [[ -z "${OMP_NUM_THREADS:-}${OMP_THREAD_LIMIT:-}" ]] || return 1
    echo 6
}
awk() {
    case "$2" in
        /proc/meminfo) echo 33554432 ;;
        /proc/self/cgroup) return 1 ;;
    esac
}""", OMP_NUM_THREADS="1", OMP_THREAD_LIMIT="1")

    def test_windows_uses_cpu_count_and_available_memory(self):
        self.assert_jobs(3, """uname() { echo MINGW64_NT-10.0; }
powershell.exe() { printf '7340032\\r\\n'; }""", NUMBER_OF_PROCESSORS="16")

    def test_windows_cpu_count_when_memory_probe_fails(self):
        self.assert_jobs(12, """uname() { echo MSYS_NT-10.0; }
powershell.exe() { return 1; }""", NUMBER_OF_PROCESSORS="12")

    def test_low_memory_does_not_produce_zero_jobs(self):
        self.assert_jobs(1, """uname() { echo CYGWIN_NT-10.0; }
powershell.exe() { echo 256; }""", NUMBER_OF_PROCESSORS="12")

    def test_getconf_fallback_and_unknown_cpu(self):
        self.assert_jobs(5, "uname() { echo Unknown; }; getconf() { echo 5; }")
        self.assert_jobs(1, "uname() { echo Unknown; }; getconf() { return 1; }")

    def test_linux_cgroup_limits_include_ancestors(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            job = root / "runner/job"
            job.mkdir(parents=True)
            (root / "cpu.max").write_text("400000 100000\n")
            (root / "runner/cpu.max").write_text("250000 100000\n")
            (job / "cpu.max").write_text("max 100000\n")
            (root / "runner/memory.max").write_text("8589934592\n")
            (root / "runner/memory.current").write_text("6442450944\n")
            (job / "memory.max").write_text("max\n")
            result = self.run_detector(
                command='aether_linux_cgroup_limits "$CGROUP_FIXTURE" /runner/job',
                CGROUP_FIXTURE=temp,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "2 2147483648")
            (job / "cpu.max").write_text("50000 100000\n")
            (root / "runner/memory.current").write_text("8589934592\n")
            result = self.run_detector(
                command='aether_linux_cgroup_limits "$CGROUP_FIXTURE" /runner/job',
                CGROUP_FIXTURE=temp,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.strip(), "1 1")

    def test_explicit_jobs_bypasses_detection_and_rejects_invalid_values(self):
        self.assert_jobs(31, "uname() { exit 99; }", JOBS="31")
        for value in ("0", "-1", "1.5", "auto"):
            with self.subTest(value=value):
                result = self.run_detector(JOBS=value)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("positive integer", result.stderr)

    def test_entry_point_passes_auto_and_manual_jobs_to_platform(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            scripts = root / "scripts"
            scripts.mkdir()
            shutil.copy(ROOT / "build.sh", root)
            shutil.copy(HELPER, scripts)
            (scripts / "build_macos.sh").write_text('printf "jobs=%s\\n" "$JOBS"\n')
            bins = root / "bin"
            bins.mkdir()
            for name, contents in {
                "uname": "echo Darwin",
                "sysctl": 'case "$2" in hw.logicalcpu) echo 12 ;; hw.memsize) echo 17179869184 ;; esac',
            }.items():
                stub = bins / name
                stub.write_text(f"#!/bin/sh\n{contents}\n")
                stub.chmod(0o755)
            env = dict(self.env, PATH=f'{bins}{os.pathsep}{self.env["PATH"]}')

            for value, flags, expected in [("", [], 7), ("9", [], 9), ("9", ["--jobs=3"], 3)]:
                with self.subTest(value=value, flags=flags):
                    result = subprocess.run(
                        ["bash", "build.sh", "macos", "debug", *flags], cwd=root,
                        text=True, capture_output=True, env=dict(env, JOBS=value),
                    )
                    self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                    self.assertIn(f"jobs={expected}\n", result.stdout)

            result = subprocess.run(
                ["bash", "build.sh", "macos", "debug", "--jobs="], cwd=root,
                text=True, capture_output=True, env=env,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("positive integer", result.stderr)


if __name__ == "__main__":
    unittest.main()
