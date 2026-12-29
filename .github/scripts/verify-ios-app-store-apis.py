#!/usr/bin/env python3
"""Check packaged iOS code for App Store Connect API and purpose-string errors."""

from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
from xml.parsers.expat import ExpatError
import zipfile


APP = "Payload/Aether.app/"
MACH_O = {b"\xcf\xfa\xed\xfe", b"\xfe\xed\xfa\xcf", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"}
ALICESOFT_BINARY = APP + "Frameworks/AetherAliceSoft.framework/AetherAliceSoft"
CAMERA_IMPORT = b"_OBJC_CLASS_$_AVCaptureVideoDataOutput"
REQUIRED_PURPOSES = {
    CAMERA_IMPORT: "NSCameraUsageDescription",
    b"_OBJC_CLASS_$_CLLocationManager": "NSLocationWhenInUseUsageDescription",
}
# These helpers don't call required-reason APIs themselves. TN3181 requires
# omitting NSPrivacyAccessedAPITypes in that case, not emitting an empty list.
NO_REQUIRED_REASON_APIS = {
    "AetherUnityCompatibility.framework",
    "AetherUnityCubism.framework",
    "AetherUnityScripting.framework",
    "AetherUnitySteam.framework",
}


def _needs_privacy_manifest(framework):
    return (framework == "UnityFramework.framework" or
            (framework.startswith("AetherUnity") and framework.endswith(".framework")))


def verify(ipa):
    failures = []
    with zipfile.ZipFile(ipa) as archive, tempfile.TemporaryDirectory() as scratch:
        names = set(archive.namelist())
        info = plistlib.loads(archive.read(APP + "Info.plist"))
        frameworks_prefix = APP + "Frameworks/"
        embedded = sorted({
            name[len(frameworks_prefix):].split("/", 1)[0]
            for name in names
            if name.startswith(frameworks_prefix) and "/" in name[len(frameworks_prefix):]
        })
        for framework in embedded:
            prefix = frameworks_prefix + framework + "/"
            fw_info_path = prefix + "Info.plist"
            if fw_info_path in names:
                fw_info = plistlib.loads(archive.read(fw_info_path))
                fw_id = fw_info.get("CFBundleIdentifier")
                if isinstance(fw_id, str) and not re.fullmatch(r"[A-Za-z0-9.-]+", fw_id):
                    failures.append(f"{fw_info_path} has invalid CFBundleIdentifier: {fw_id}")
            if not _needs_privacy_manifest(framework):
                continue
            manifest_path = prefix + "PrivacyInfo.xcprivacy"
            if manifest_path not in names:
                failures.append(f"{prefix} is missing PrivacyInfo.xcprivacy")
                continue
            try:
                manifest = plistlib.loads(archive.read(manifest_path))
            except (plistlib.InvalidFileException, ValueError, ExpatError):
                failures.append(f"{manifest_path} is not a valid plist")
                continue
            if not isinstance(manifest, dict):
                failures.append(f"{manifest_path} must be a dictionary")
                continue
            if framework in NO_REQUIRED_REASON_APIS:
                if manifest.get("NSPrivacyTracking") is not False:
                    failures.append(f"{manifest_path} must declare NSPrivacyTracking as false")
                if "NSPrivacyAccessedAPITypes" not in manifest:
                    continue
            api_types = manifest.get("NSPrivacyAccessedAPITypes")
            if not isinstance(api_types, list) or not api_types:
                failures.append(f"{manifest_path} must declare NSPrivacyAccessedAPITypes")
                continue
            for index, entry in enumerate(api_types):
                field = f"{manifest_path} NSPrivacyAccessedAPITypes[{index}]"
                if not isinstance(entry, dict):
                    failures.append(f"{field} must be a dictionary")
                    continue
                category = entry.get("NSPrivacyAccessedAPIType")
                reasons = entry.get("NSPrivacyAccessedAPITypeReasons")
                if not isinstance(category, str) or not category.strip():
                    failures.append(f"{field} must declare a nonempty NSPrivacyAccessedAPIType")
                if not isinstance(reasons, list) or not reasons or not all(
                    isinstance(reason, str) and reason.strip() for reason in reasons
                ):
                    failures.append(f"{field} must declare NSPrivacyAccessedAPITypeReasons as a nonempty list of strings")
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
                if symbol not in imports:
                    continue
                # Unity's app-wide purpose must not mask an unused SDL camera import.
                if item.filename == ALICESOFT_BINARY and symbol == CAMERA_IMPORT:
                    failures.append(f"{item.filename} imports an unused camera API; disable SDL_CAMERA")
                    continue
                description = info.get(key)
                if not (isinstance(description, str) and description.strip()):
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
