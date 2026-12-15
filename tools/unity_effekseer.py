"""Stage the pinned Effekseer Unity plug-in for Apple Mono players."""
import hashlib
from pathlib import Path
import plistlib
import shutil
import subprocess
import tarfile
import tempfile
import zipfile


RELEASE = "EffekseerForUnity160b"
SHA256 = "b9fb443fd23540397e5fd9c2928a50c73972934bde3e7d5a172d26caabff078f"
# Asset GUIDs in the official .unitypackage. Extract just the platform binary.
MAC = "04fbbd6af322a1b4b89bc7223933a60d"
IOS = "31073c11925c70e4da319834a2a236e0"


def extract(cache, resources, guid, destination):
    archive = cache / (RELEASE + ".zip")
    if not archive.exists():
        with tempfile.TemporaryDirectory(dir=cache) as work:
            tmp = Path(work) / archive.name
            subprocess.run(["curl", "-fsSL", "--retry", "3", "--proto", "=https", "--proto-redir", "=https",
                            "-o", tmp, "https://effekseer.sakura.ne.jp/Releases/" + archive.name], check=True)
            if hashlib.sha256(tmp.read_bytes()).hexdigest() != SHA256:
                raise ValueError("Unexpected Effekseer Unity archive")
            tmp.replace(archive)
    elif hashlib.sha256(archive.read_bytes()).hexdigest() != SHA256:
        raise ValueError(f"Invalid Effekseer Unity cache at {archive}")
    resources.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(archive) as package:
        (resources / "Effekseer-LICENSE.txt").write_bytes(package.read(RELEASE + "/LICENSE"))
        with package.open(RELEASE + "/Effekseer.unitypackage") as stream, tarfile.open(fileobj=stream, mode="r|gz") as assets:
            for entry in assets:
                if entry.isfile() and entry.name == guid + "/asset":
                    with assets.extractfile(entry) as source, destination.open("wb") as output:
                        shutil.copyfileobj(source, output)
                    return
    raise ValueError("Missing Effekseer Unity native plug-in")


def stage_mac(cache, helpers, resources):
    # The SDKs run as x86_64. Keep one shared copy outside the player templates.
    binary = helpers / "EffekseerUnity"
    with tempfile.TemporaryDirectory(dir=cache) as work:
        plugin = Path(work) / "EffekseerUnity"
        extract(cache, resources, MAC, plugin)
        subprocess.run(["lipo", plugin, "-thin", "x86_64", "-output", binary], check=True)
    binary.chmod(0o755)
    subprocess.run(["codesign", "--force", "--sign", "-", binary], check=True)


def stage_ios(cache, frameworks, resources):
    name = "AetherUnityEffekseer"
    framework = frameworks / (name + ".framework")
    framework.mkdir()
    with tempfile.TemporaryDirectory(dir=cache) as work:
        plugin = Path(work) / "libEffekseerUnity.a"
        extract(cache, resources, IOS, plugin)
        # Metal uses Effekseer's managed Unity renderer. Link the P/Invoke
        # interface only, excluding the standalone OpenGL registration hook.
        symbols = subprocess.check_output(["xcrun", "nm", "-arch", "arm64", "-gU", plugin], text=True)
        exports = {line.split()[-1] for line in symbols.splitlines() if " T " in line}
        exports = {s for s in exports if s.startswith(("_Effekseer", "_GetUnity")) or
                   s in ("_StartNetwork", "_StopNetwork", "_UpdateNetwork")}
        exports -= {"_EffekseerUnityPluginLoad", "_EffekseerUnityPluginUnload"}
        if len(exports) != 72 or "_EffekseerInit" not in exports:
            raise ValueError("Unexpected Effekseer iOS API")
        names = Path(work) / "exports"
        names.write_text("".join(s + "\n" for s in sorted(exports)))
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios16",
                        "-isysroot", sdk, "-dynamiclib", "-Wl,-dead_strip", "-Wl,-force_load," + str(plugin),
                        "-Wl,-exported_symbols_list," + str(names), "-framework", "OpenGLES", "-framework", "Foundation",
                        "-Wl,-install_name,@rpath/" + framework.name + "/" + name, "-o", framework / name], check=True)
    props = {"CFBundleIdentifier": "org.aetherkiri.unityeffekseer", "CFBundleExecutable": name,
             "CFBundleName": name, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.60.2",
             "CFBundlePackageType": "FMWK", "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "16.0"}
    (framework / "Info.plist").write_bytes(plistlib.dumps(props))
    return framework / name
