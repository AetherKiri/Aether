"""Link a versioned arm64 Unity framework from the official iOS Build Support SDK."""
import concurrent.futures
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

from unity_legacy_sdk import RELEASES
from stage_ios_game_import import app_target, read_project

HOST = Path(__file__).resolve().parents[1] / "bridge/unity_runtime/legacy_ios_host.mm"


def command(args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise RuntimeError(result.stdout[-4500:])


def compile_player(version, sdk, build):
    name = "AetherUnity" + version.split(".")[0]
    clang = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--find", "clang++"], text=True).strip()
    sysroot = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    target = ["-target", "arm64-apple-ios16.0", "-isysroot", sysroot]
    root = sdk / "Trampoline"
    cpp = sdk / "il2cpp/libil2cpp/include"
    libraries = root / "Libraries"
    build.mkdir(parents=True, exist_ok=True)
    info = read_project(root / "Unity-iPhone.xcodeproj")
    objects = info["objects"]
    _, app = app_target(info)
    sources = next(objects[p]["files"] for p in app["buildPhases"] if objects[p]["isa"] == "PBXSourcesBuildPhase")
    paths = {f.name: f for f in root.rglob("*") if f.is_file()}
    units = [paths[Path(objects[objects[i]["fileRef"]]["path"]).name] for i in sources]
    units = [u for u in units if u.name != "main.mm"] + [HOST]
    include = ["-I" + str(p) for p in (root, root / "Classes", root / "Classes/Unity", root / "Classes/UI", libraries, cpp)]
    flags = [*target, "-Wno-deprecated-declarations", "-Wno-incompatible-pointer-types",
             "-Wno-deprecated-non-prototype", "-Wno-unguarded-availability-new", "-fblocks", "-O1", *include]
    # A legacy standalone player normally resolves both game data and saves relative
    # to the main application. Change those lookups in the SDK build copy only.
    patches = {
        "UnityAppController.mm": [('[[[NSBundle mainBundle] bundlePath] UTF8String]', 'getenv("EMU_APPLE_DATA_ROOT")')],
        "Filesystem.mm": [('[NSBundle mainBundle].bundlePath', '[NSString stringWithUTF8String:getenv("EMU_APPLE_DATA_ROOT")]'),
                          ('RETURN_SPECIAL_DIR(NSDocumentDirectory);','return getenv("EMU_APPLE_SAVE_ROOT");')]
    }

    def compile_one(source):
        input_file = source
        if source.name in patches:
            text = source.read_text(encoding="utf-8-sig")
            for old, new in patches[source.name]:
                if text.count(old) != 1:
                    raise ValueError(f"Unexpected {version} SDK layout in {source.name}: {old}")
                text = text.replace(old, new)
            input_file = build / source.name
            input_file.write_text(text)
        obj = build / (source.name + ".o")
        args = [clang, *flags]
        if source.suffix in (".m", ".mm"):
            args.extend(["-fobjc-arc", "-x", "objective-c++"])
        args.extend(["-std=gnu++14", "-include", root / "Classes/Prefix.pch",
                     "-DRUNTIME_IL2CPP=1", "-DAETHER_UNITY_FRAMEWORK=" + name, "-c", input_file, "-o", obj])
        command(args)
        return obj

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(6, os.cpu_count() or 1)) as pool:
        object_files = list(pool.map(compile_one, units))
    response = build / "objects.rsp"
    response.write_text("".join('"' + str(p).replace('\\', '\\\\').replace('"', '\\"') + '"\n' for p in object_files))
    framework = build / (name + ".framework")
    framework.mkdir(exist_ok=True)
    dylib = framework / name
    frameworks = sorted(set(re.findall(r"(\w+)\.framework in Frameworks", (root / "Unity-iPhone.xcodeproj/project.pbxproj").read_text())))
    args = [clang, *target, "-dynamiclib", "-Wl,-dead_strip", "-Wl,-install_name,@rpath/" + framework.name + "/" + name,
            "@" + str(response), libraries / "libiPhone-lib-il2cpp.a", libraries / "libil2cpp.a", "-lz", "-liconv", "-lc++"]
    for f in frameworks:
        args.extend(["-framework", f])
    command([*args, "-o", dylib])
    command(["lipo", dylib, "-verify_arch", "arm64"])
    props = {"CFBundleIdentifier": "org.aetherkiri." + name.lower(), "CFBundleName": name, "CFBundleExecutable": name,
             "CFBundleShortVersionString":"1.0", "CFBundleVersion":"1", "CFBundlePackageType":"FMWK",
             "NSPrincipalClass":name, "CFBundleSupportedPlatforms":["iPhoneOS"], "MinimumOSVersion":"16.0"}
    (framework / "Info.plist").write_bytes(plistlib.dumps(props))
    return framework

def stage_players(sdks, cache, frameworks, resources):
    recipe = HOST.read_bytes() + Path(__file__).read_bytes() + subprocess.check_output(["xcodebuild", "-version"])
    recipe += subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"])
    catalog = {}
    for version, sdk in sdks.items():
        name = "AetherUnity" + version.split(".")[0]
        sdk_checksum = RELEASES[version][3]
        fingerprint = hashlib.sha256(recipe + sdk_checksum.encode()).hexdigest()[:16]
        directory = cache / "ios-players" / fingerprint / version
        directory.mkdir(parents=True, exist_ok=True)
        binary = directory / (name + ".framework")
        if not binary.is_dir():
            with tempfile.TemporaryDirectory(dir=directory) as tmp:
                result = compile_player(version, sdk, Path(tmp))
                result.rename(binary)
        command(["lipo", binary / name, "-verify_arch", "arm64"])
        shutil.copytree(binary, frameworks / binary.name)
        catalog[version] = {"framework": name, "architecture": "arm64", "backend": "il2cpp", "sdk": sdk_checksum}
    (resources / "legacy-players.plist").write_bytes(plistlib.dumps(catalog))
