#!/usr/bin/env python3
"""Stage the prepared Flutter variant of the Ren'Py Android SDK."""

import argparse
import json
from pathlib import Path
import shutil
import tempfile
from typing import Optional


ARCHITECTURES = {"arm64-v8a": "arm64", "x86_64": "x86_64"}
FLUTTER_JAVA = Path(__file__).resolve().parents[4] / "bridge/renpy_runtime/android/flutter"


def stage(destination: Path, abi: str, runtime: Optional[Path]) -> None:
    if runtime is None:
        if destination.is_dir():
            shutil.rmtree(destination)
        return

    metadata = json.loads((runtime / ".aether-runtime-ready.json").read_text())
    if any(metadata.get(key) != value for key, value in {
        "platform": "android", "arch": ARCHITECTURES[abi], "android_host": "flutter", "version": "8.5.3",
    }.items()):
        raise ValueError(f"Prepare the Flutter Ren'Py Android SDK for {abi} before staging it")

    files = [
        f"jni/{abi}/libaether_renpy_android.so",
        f"jni/{abi}/librenpython.so",
        "assets/aether_renpy_runtime.zip",
        "assets/aether_renpy_runtime.sha256",
        *(f"assets/aether_renpy_host/{name}" for name in ("embedded.py", "host.py", "overlay.rpy")),
    ]
    if not (runtime / "java/org/aether/renpy/FlutterRenpyActivity.java").is_file():
        raise ValueError("The Flutter Ren'Py Activity is missing from the prepared SDK")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as workspace:
        pending = Path(workspace) / "renpy"
        shutil.copytree(runtime / "java", pending / "java")
        shutil.copytree(FLUTTER_JAVA, pending / "java", dirs_exist_ok=True)
        for name in files:
            target = pending / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(runtime / name, target)
        (pending / ".complete").touch()
        if destination.is_dir():
            shutil.rmtree(destination)
        pending.rename(destination)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("abi", choices=ARCHITECTURES)
    parser.add_argument("--runtime", type=Path)
    args = parser.parse_args()
    stage(args.destination, args.abi, args.runtime)
