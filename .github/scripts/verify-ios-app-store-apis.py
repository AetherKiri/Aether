#!/usr/bin/env python3
"""Check packaged iOS code for App Store Connect API and purpose-string errors."""

from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile


APP = "Payload/Aether.app/"
MACH_O = {b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}
REQUIRED_PURPOSES = {
    b"_OBJC_CLASS_$_AVCaptureVideoDataOutput": "NSCameraUsageDescription",
    b"_OBJC_CLASS_$_CLLocationManager": "NSLocationWhenInUseUsageDescription",
}


def inspect_binary(binary, label, info, failures):
    # Modern linkers can remove the undefined symbol table while retaining
    # ObjC class imports in chained fixups.
    imports = set(subprocess.check_output(["xcrun", "dyld_info", "-imports", binary]).split())
    if b"_OBJC_CLASS_$_UIWebView" in imports:
        failures.append(f"{label} imports the deprecated UIWebView class")
    for symbol, key in REQUIRED_PURPOSES.items():
        description = info.get(key)
        if symbol in imports and not (isinstance(description, str) and description.strip()):
            failures.append(f"{label} requires {key} in Aether.app/Info.plist")


def verify(path):
    failures = []
    if path.is_dir():
        info = plistlib.loads((path / "Info.plist").read_bytes())
        for entry in path.rglob("*"):
            if not entry.is_file() or entry.is_symlink():
                continue
            with entry.open("rb") as source:
                if source.read(4) not in MACH_O:
                    continue
            inspect_binary(entry, entry.relative_to(path), info, failures)
    else:
        with zipfile.ZipFile(path) as archive, tempfile.TemporaryDirectory() as scratch:
            info = plistlib.loads(archive.read(APP + "Info.plist"))
            binary = Path(scratch) / "executable"
            for item in archive.infolist():
                if not item.filename.startswith(APP) or item.file_size < 4:
                    continue
                with archive.open(item) as source:
                    magic = source.read(4)
                    if magic not in MACH_O:
                        continue
                    with binary.open("wb") as output:
                        output.write(magic)
                        shutil.copyfileobj(source, output)
                inspect_binary(binary, item.filename, info, failures)
    if failures:
        raise ValueError("\n".join(failures))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} <Aether.app or Aether.ipa>")
    try:
        verify(Path(sys.argv[1]))
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
