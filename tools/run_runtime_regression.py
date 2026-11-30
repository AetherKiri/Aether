#!/usr/bin/env python3
"""Run an opt-in runtime regression on macOS or a connected iOS device.

Cases and writable-state seeds are local inputs. No image files are saved.
"""
import argparse
import datetime as dt
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import time
import uuid


PROBE = "res://scripts/runtime_regression_probe.gd"


def macos_command(args):
    if args.app:
        bundle = args.app.resolve()
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        name = info.get("CFBundleExecutable", "")
        if not isinstance(name, str) or not name or Path(name).name != name:
            raise ValueError("Invalid macOS bundle executable")
        executable = bundle / "Contents/MacOS" / name
        if not executable.is_file():
            raise ValueError("Missing macOS bundle executable")
        # Export templates may disable path overrides. Launch their own PCK.
        return [str(executable)]
    return [args.godot, "--path", str(args.project.resolve())]


def read_report(path):
    report = json.loads(path.read_text())
    if not isinstance(report, dict) or not isinstance(report.get("events", []), list):
        raise ValueError("Invalid regression result")
    return report


def cleanup_result(report):
    """Only an explicit event after engine destruction completes a device run."""
    events = report.get("events", [])
    if not events or not isinstance(events[-1], dict):
        return None
    final = events[-1]
    if final.get("event") != "cleanup_complete":
        return None
    code = final.get("exit_code")
    if type(code) is not int:
        return None
    if code == 0 and (len(events) < 2 or not isinstance(events[-2], dict)
            or events[-2].get("event") != "passed"):
        return None
    return code


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", type=Path)
    parser.add_argument("--platform", choices=("macos", "ios"), required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seed", type=Path, help="Copy this writable-state tree into the isolated run")
    parser.add_argument("--game", help="Override the case's game_path on this host or device")
    parser.add_argument("--pointer-input", choices=("mouse", "touch", "virtual_mouse"),
        help="Click through direct player input, ScreenTouch, or the virtual Mouse-mode trackpad")
    parser.add_argument("--timeout", type=int, default=180)
    parser.add_argument("--no-diagnostics", action="store_true",
        help="Measure playback without enabling the diagnostic session or performance overlay")
    parser.add_argument("--device")
    parser.add_argument("--bundle", help="Installed development app bundle ID")
    parser.add_argument("--prepare-only", action="store_true",
        help="iOS: queue a one-shot case for the app's next normal launch")
    parser.add_argument("--project", type=Path, help="Godot project containing the probe")
    parser.add_argument("--app", type=Path, help="macOS: launch an exported .app containing the probe")
    parser.add_argument("--godot", default="godot")
    parser.add_argument("--user-data-dir", type=Path, help="The project's macOS user:// directory")
    return parser.parse_args()


def main():
    args = arguments()
    if args.platform == "ios" and (not args.device or not args.bundle):
        raise SystemExit("iOS requires --device and --bundle")
    if args.platform == "macos" and (not (args.project or args.app) or not args.user_data_dir):
        raise SystemExit("macOS requires --project or --app, and --user-data-dir")
    if args.app and (args.platform != "macos" or args.project):
        raise SystemExit("--app is macOS-only and cannot be combined with --project")
    if args.timeout <= 0:
        raise SystemExit("--timeout must be positive")
    if args.prepare_only and args.platform != "ios":
        raise SystemExit("--prepare-only requires iOS")
    config = json.loads(args.case.read_text())
    if not isinstance(config, dict) or not isinstance(config.get("steps"), list) or not config["steps"]:
        raise SystemExit("Case must contain a nonempty steps array")
    run_id = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ-") + uuid.uuid4().hex[:8]
    output = args.output.resolve() / run_id
    output.mkdir(parents=True)
    config["writable_root"] = "user://regressions/" + run_id
    config["probe_script"] = PROBE
    if args.game:
        config["game_path"] = args.game
    if args.pointer_input:
        config["pointer_input"] = args.pointer_input
    (output / "case.json").write_text(json.dumps(config, ensure_ascii=False, indent=2))
    isolated = output / "seed"
    if args.seed:
        shutil.copytree(args.seed, isolated)
    else:
        isolated.mkdir()
    # A seeded result must never be accepted as evidence of this execution.
    (isolated / "regression-result.json").unlink(missing_ok=True)
    env = os.environ.copy()
    if args.platform == "macos":
        env["AETHERKIRI_CLI_PROBE_SCRIPT"] = PROBE
        env["AETHERKIRI_TEST_CONFIG_JSON"] = json.dumps(config, ensure_ascii=False)
    probe_environment = {"AETHERKIRI_DIAGNOSTICS": "0" if args.no_diagnostics else "1"}
    if args.no_diagnostics:
        probe_environment["AETHERKIRI_PERF_OVERLAY"] = "off"
    env.update(probe_environment)

    def device(*command, name, check=True):
        with (output / (name + ".log")).open("w") as log:
            return subprocess.run(["xcrun", "devicectl", *command,
                "--json-output", str(output / (name + ".json"))],
                env=env, stdout=log, stderr=subprocess.STDOUT, check=check, timeout=45)

    if args.platform == "ios":
        remote = "Documents/regressions/" + run_id
        # The app creates its isolated writable root during initialization.
        # devicectl cannot copy an empty directory to a path that does not yet
        # exist, so only transfer a seed when it actually contains state.
        if any(isolated.iterdir()):
            device("device", "copy", "to", "--device", args.device,
                "--domain-type", "appDataContainer", "--domain-identifier", args.bundle,
                "--source", str(isolated), "--destination", remote, name="seed-copy")
        # A long case can exceed the host's per-argument limit when serialized
        # into devicectl's launch environment. Use the existing one-shot file
        # transport for immediate runs as well as deferred launches.
        device("device", "copy", "from", "--device", args.device,
            "--domain-type", "appDataContainer", "--domain-identifier", args.bundle,
            "--source", "Documents/aetherkiri-probe-request.json",
            "--destination", str(output / "previous-request.json"),
            name="previous-request", check=False)
        device("device", "copy", "to", "--device", args.device,
            "--domain-type", "appDataContainer", "--domain-identifier", args.bundle,
            "--source", str(output / "case.json"),
            "--destination", "Documents/aetherkiri-probe-request.json", name="queue-case")
        if args.prepare_only:
            summary = {"prepared": True, "passed": None, "run_id": run_id,
                "result_source": remote + "/regression-result.json", "artifacts": str(output)}
            (output / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
            print(json.dumps(summary, ensure_ascii=False), flush=True)
            return 0
        result_path = output / "regression-result.json"
        device("device", "process", "launch", "--device", args.device,
            "--terminate-existing", "--environment-variables", json.dumps(probe_environment),
            args.bundle, name="launch")
        launched = json.loads((output / "launch.json").read_text())["result"]["process"]
        launch_pid = int(launched["processIdentifier"])
        if launch_pid <= 0:
            raise SystemExit("Launch did not return a valid process ID")
    else:
        writable = args.user_data_dir.resolve() / "regressions" / run_id
        shutil.copytree(isolated, writable)
        result_path = writable / "regression-result.json"
        command = macos_command(args)

    print(f"Running {config.get('name', args.case.stem)} on {args.platform}; artifacts: {output}", flush=True)
    timed_out = False
    process_exit_code = None
    device_cleanup_code = None
    device_stopped = True
    if args.platform == "ios":
        deadline = time.monotonic() + args.timeout
        while time.monotonic() < deadline:
            device("device", "copy", "from", "--device", args.device,
                "--domain-type", "appDataContainer", "--domain-identifier", args.bundle,
                "--source", remote + "/regression-result.json", "--destination", str(result_path),
                name="result-copy", check=False)
            try:
                device_cleanup_code = cleanup_result(read_report(result_path))
            except (OSError, ValueError):
                pass
            if device_cleanup_code is not None:
                break
            time.sleep(2)
        timed_out = device_cleanup_code is None
        # A successful engine teardown need not terminate the iOS app process.
        # Stop only the PID returned by this launch, after checking its identity.
        device("device", "info", "processes", "--device", args.device,
            "--filter", f"processIdentifier == {launch_pid}", name="final-processes")
        running = json.loads((output / "final-processes.json").read_text())["result"]["runningProcesses"]
        for candidate in running:
            if (candidate.get("processIdentifier") == launch_pid
                    and candidate.get("executable") == launched.get("executable")):
                stopped = device("device", "process", "terminate", "--device", args.device,
                    "--pid", str(launch_pid), name="terminate", check=False)
                device_stopped = stopped.returncode == 0
        device("device", "copy", "from", "--device", args.device,
            "--domain-type", "appDataContainer", "--domain-identifier", args.bundle,
            "--source", "Documents/aetherkiri-device-probe.log",
            "--destination", str(output / "device-probe.log"), name="probe-log", check=False)
    else:
        with (output / "console.log").open("w") as log:
            process = subprocess.Popen(command, env=env, stdout=log, stderr=subprocess.STDOUT)
            deadline = time.monotonic() + args.timeout
            while process.poll() is None and time.monotonic() < deadline:
                time.sleep(0.25)
            if process.poll() is None:
                timed_out = True
                process.terminate()
                try:
                    process.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait(timeout=10)
        process_exit_code = process.returncode

    if args.platform == "ios":
        device("device", "copy", "from", "--device", args.device,
            "--domain-type", "appDataContainer", "--domain-identifier", args.bundle,
            "--source", remote + "/regression-result.json", "--destination", str(result_path),
            name="result-copy", check=False)
    elif result_path.exists():
        shutil.copy2(result_path, output / result_path.name)

    report_error = None
    try:
        report = read_report(result_path) if result_path.exists() else {}
    except (OSError, ValueError) as error:
        report, report_error = {}, str(error)
    events = report.get("events", [])
    completed = cleanup_result(report)
    if args.platform == "ios":
        passed = not timed_out and device_stopped and completed == 0
    else:
        passed = (not timed_out and process_exit_code == 0 and bool(events)
            and isinstance(events[-1], dict)
            and (events[-1].get("event") == "passed" or completed == 0))
    summary = {"passed": passed, "timed_out": timed_out,
        "process_exit_code": process_exit_code, "run_id": run_id,
        "last_event": {key: value for key, value in events[-1].items() if key != "state"}
            if events and isinstance(events[-1], dict) else None,
        "artifacts": str(output),
        "report_error": report_error}
    if args.platform == "ios":
        summary.update(engine_cleanup_exit_code=completed, device_process_stopped=device_stopped)
    (output / "summary.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2))
    print(json.dumps(summary, ensure_ascii=False), flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
