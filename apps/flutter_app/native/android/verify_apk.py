#!/usr/bin/env python3
"""Verify the Flutter APK contains a complete native runtime for its selected ABI."""

import argparse
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile


ABI_DETAILS = {
    "arm64-v8a": ("aarch64-linux-android", "AArch64"),
    "x86_64": ("x86_64-linux-android", "Advanced Micro Devices X86-64"),
}
FLUTTER_LIBRARIES = {"libflutter.so", "libapp.so", "libVkLayer_khronos_validation.so"}
REQUIRED = {
    "libaether_flutter_android.so",
    "libaether_native_host.so",
    "libc++_shared.so",
    "libengine_api.so",
    "libflutter.so",
}


def verify(abi: str, ndk: Path, apk: Path) -> None:
    triple, machine = ABI_DETAILS[abi]
    prebuilt, = (ndk / "toolchains/llvm/prebuilt").iterdir()
    readelf = prebuilt / "bin/llvm-readelf"
    platform_libs = prebuilt / "sysroot/usr/lib" / triple / "24"
    system_libraries = {path.name for path in platform_libs.glob("*.so")}
    with zipfile.ZipFile(apk) as archive, tempfile.TemporaryDirectory() as folder:
        entries = [entry for entry in archive.namelist() if re.fullmatch(r"lib/[^/]+/[^/]+\.so", entry)]
        abis = {entry.split("/")[1] for entry in entries}
        if abis != {abi} or len(entries) != len(set(entries)):
            raise ValueError(f"Expected a single native slice for {abi}, found {sorted(abis)}")
        libraries = {Path(entry).name for entry in entries}
        if missing := REQUIRED - libraries:
            raise ValueError(f"Missing Flutter or Aether library: {sorted(missing)}")
        for entry in entries:
            path = Path(archive.extract(entry, folder))
            # Check Aether's closure against the same NDK/API used for compilation.
            # Flutter's own binaries may select newer system APIs at runtime.
            flags = ["-h", "-d"] if path.name not in FLUTTER_LIBRARIES else ["-h"]
            metadata = subprocess.check_output([str(readelf), *flags, str(path)], text=True)
            actual_machine = re.search(r"^\s*Machine:\s*(.+)$", metadata, re.MULTILINE)
            if not actual_machine or actual_machine.group(1) != machine:
                raise ValueError(f"{path.name} does not target {abi}")
            needed = set(re.findall(r"\(NEEDED\).+?\[([^\]]+)\]", metadata))
            if missing := needed - libraries - system_libraries:
                raise ValueError(f"{path.name} has unstaged dependencies: {sorted(missing)}")
        required_assets = {
            "assets/aetherkiri-runtime-cjk.otf",
            "assets/aether_tyrano_host.js",
            "assets/flutter_assets/assets/godot/ui/astryx/library_selected.svg",
            "assets/flutter_assets/assets/godot/fonts/Figtree-Regular.ttf",
        }
        if missing := required_assets - set(archive.namelist()):
            raise ValueError(f"Missing assets: {sorted(missing)}")
        print(f"Verified {abi} native libraries in {apk}: {', '.join(sorted(libraries))}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("abi", choices=ABI_DETAILS)
    parser.add_argument("ndk", type=Path)
    parser.add_argument("apk", type=Path)
    args = parser.parse_args()
    verify(args.abi, args.ndk, args.apk)
