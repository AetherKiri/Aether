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
REQUIRED_PRIVACY_MANIFEST_FRAMEWORKS = (
    "UnityFramework.framework",
    "AetherUnity2017.framework",
    "AetherUnity2018.framework",
    "AetherUnityManaged.framework",
)


def verify(ipa):
    failures = []
    with zipfile.ZipFile(ipa) as archive, tempfile.TemporaryDirectory() as scratch:
        names = set(archive.namelist())
        info = plistlib.loads(archive.read(APP + "Info.plist"))
        for framework in REQUIRED_PRIVACY_MANIFEST_FRAMEWORKS:
            prefix = APP + "Frameworks/" + framework + "/"
            if not any(name.startswith(prefix) for name in names):
                continue
            manifest_path = prefix + "PrivacyInfo.xcprivacy"
            if manifest_path not in names:
                failures.append(f"{prefix} is missing PrivacyInfo.xcprivacy")
                continue
            manifest = plistlib.loads(archive.read(manifest_path))
            api_types = manifest.get("NSPrivacyAccessedAPITypes")
            if not isinstance(manifest, dict) or not isinstance(api_types, list) or not api_types:
                failures.append(f"{manifest_path} must declare NSPrivacyAccessedAPITypes")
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
            # Modern Apple linkers can remove the undefined symbol table while
            # retaining ObjC class imports in chained fixups.
            imports = set(subprocess.check_output(["xcrun", "dyld_info", "-imports", binary]).split())
            if b"_OBJC_CLASS_$_UIWebView" in imports:
                failures.append(f"{item.filename} imports the deprecated UIWebView class")
            for symbol, key in REQUIRED_PURPOSES.items():
                description = info.get(key)
                if symbol in imports and not (isinstance(description, str) and description.strip()):
                    failures.append(f"{item.filename} requires {key} in Aether.app/Info.plist")
    if failures:
        raise ValueError("\n".join(failures))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} <Aether.ipa>")
    try:
        verify(Path(sys.argv[1]))
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
