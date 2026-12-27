#!/usr/bin/env python3
"""Stage AetherUnity's importer and matching Apple player into an Aether export."""
import argparse
import fcntl
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import zipfile

import unity_effekseer
from unity_mobile_il2cpp import write_ios_privacy_manifest
from build_legacy_unity_ios import stage_players
from unity_legacy_sdk import (IOS_IPA, build_mac_presentation, install_mac_players, install_mac_presentation,
                              verify_managed_host)
from stage_ios_game_import import app_target, read_project, write_project

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "packages/AetherUnity"
HLSLCC_REV = "3ea1fcd6bd0ac445bc078de0bf32f0950188577b"
PACK_VERSION = "2022.3.62f3"


def run(*args):
    subprocess.run(args, check=True)


def digest(path):
    value = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def compiler_source(cache):
    override = os.environ.get("AETHER_UNITY_HLSLCC")
    if override:
        return Path(override).resolve(strict=True)
    source = cache / "HLSLcc"
    if not source.exists():
        with tempfile.TemporaryDirectory(dir=cache) as work:
            checkout = Path(work) / "src"
            archive = Path(work) / "HLSLcc.tar.gz"
            run("curl", "-fsSL", "--retry", "3", "--proto", "=https", "--proto-redir", "=https", "-o", archive,
                "https://codeload.github.com/Unity-Technologies/HLSLcc/tar.gz/" + HLSLCC_REV)
            if digest(archive) != "f07b9c04c1090216b0d434d3b87ad986b2231257ecb76f42de9dd4c12224f2a0":
                raise ValueError("Unity HLSLcc source checksum mismatch")
            checkout.mkdir()
            run("tar", "-xzf", archive, "--strip-components=1", "-C", checkout)
            checkout.rename(source)
    return source


def build_importer(cache, platform, arch):
    build = cache / ("runtime-" + platform + "-" + arch)
    settings = ["-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release", "-DHLSLCC=" + str(compiler_source(cache)),
                "-DCMAKE_OSX_ARCHITECTURES=" + arch]
    if platform == "ios":
        settings.extend(["-DCMAKE_SYSTEM_NAME=iOS", "-DCMAKE_OSX_SYSROOT=iphoneos", "-DCMAKE_OSX_DEPLOYMENT_TARGET=16.0"])
    else:
        settings.append("-DCMAKE_OSX_DEPLOYMENT_TARGET=13.0")
    run("cmake", "-S", PACKAGE / "runtime", "-B", build, *settings)
    run("cmake", "--build", build, "--target", "emuimport", "--parallel", "6")
    return build


def install_il2cpp_players(helpers, resources, cache, arch):
    build = cache / ("il2cpp-macos-" + arch)
    intel = cache / "il2cpp-macos-x86_64"
    if arch == "arm64":
        for cpu, target in (("arm64", build), ("x86_64", intel)):
            run("cmake", "-S", PACKAGE / "runtime", "-B", target, "-G", "Ninja",
                "-DCMAKE_BUILD_TYPE=Release", "-DBUILD_TESTING=OFF", "-DAETHER_UNITY_COMPONENT=il2cpp",
                "-DCMAKE_OSX_ARCHITECTURES=" + cpu, "-DCMAKE_OSX_DEPLOYMENT_TARGET=13.0")
            run("cmake", "--build", target, "--target", "aether_unity_gameassembly", "--parallel", "6")
    run(sys.executable, PACKAGE / "runtime/apple/stage_il2cpp_player.py", helpers, resources, PACKAGE / "dist",
        build / "GameAssembly.dylib", build / "Blink-LICENSE.txt", arch,
        "--intel-library", intel / "GameAssembly.dylib", "--cache", cache / "il2cpp-player-archives")


def host_version(data):
    with (data / "globalgamemanagers").open("rb") as stream:
        header = stream.read(160)
    if int.from_bytes(header[8:12], "big") != 22:
        raise ValueError("AetherUnity host does not contain serialized file format 22")
    return header[48:].split(b"\0", 1)[0].decode("ascii")


def verify_host_assemblies(data):
    verify_managed_host((data / "ScriptingAssemblies.json").read_bytes())
    for folder in ("Raw", "StreamingAssets"):
        if any(p.is_file() for p in (data / folder).rglob("*.dll")):
            raise ValueError("Found guest DLLs in the host streaming data")


def stamp(resources, fingerprint):
    resources.mkdir(parents=True, exist_ok=True)
    (resources / "pack-id").write_text("aether-unity/1\n" + PACK_VERSION + "\n" + fingerprint + "\n")


def mac_host(cache):
    override = os.environ.get("AETHER_UNITY_MAC_HOST")
    if override:
        return Path(override).resolve(strict=True)
    built = PACKAGE / "build/generic-mac/EmuHost.app"
    if built.is_dir():
        return built
    editor = Path(os.environ.get("AETHER_UNITY_EDITOR", PACKAGE / "tools/Unity/Unity.app/Contents/MacOS/Unity"))
    if not editor.is_file():
        return None
    project = PACKAGE / "_poc/apple/MacHost"
    output = cache / "generic-mac/EmuHost.app"
    output.parent.mkdir(exist_ok=True)
    # Setup can trigger an editor domain reload before completing on its first run.
    for index, method in enumerate(("Setup", "Setup", "Generate", "Build")):
        run(editor, "-batchmode", "-nographics", "-quit", "-projectPath", project,
            "-buildTarget", "OSXUniversal", "-executeMethod", "EmuHost.Editor.EmuBuild." + method,
            "-logFile", output.parent / f"{index}-{method}.log", "-emuTarget", "Mac64", "-emuGeneric",
            "-emuLibil2cpp", PACKAGE / "_poc/unity/libil2cpp_hybridclr", "-emuOut", output)
    return output


def stage_mac(app, cache, arch):
    helpers = app / "Contents/Helpers/AetherUnity"
    helpers.mkdir(parents=True, exist_ok=True)
    resources = app / "Contents/Resources/aether-unity"
    importer = helpers / "emuimport"
    if not (PACKAGE / "runtime/CMakeLists.txt").is_file():
        importer.unlink(missing_ok=True)
        (helpers / "EffekseerUnity").unlink(missing_ok=True)
        (resources / "Effekseer-LICENSE.txt").unlink(missing_ok=True)
        (resources / "legacy-players.plist").unlink(missing_ok=True)
        if (resources / "managed").is_dir():
            shutil.rmtree(resources / "managed")
        for player in helpers.glob("Unity*.app"):
            shutil.rmtree(player)
        if (helpers / "IL2CPP").is_dir():
            shutil.rmtree(helpers / "IL2CPP")
        (resources / "il2cpp-players.plist").unlink(missing_ok=True)
        for name in ("Blink-LICENSE.txt", "Dyncall-LICENSE.txt", "BearSSL-LICENSE.txt"):
            (resources / name).unlink(missing_ok=True)
        (resources / "pack-id").unlink(missing_ok=True)
        if (helpers / "EmuHost.app").is_dir():
            shutil.rmtree(helpers / "EmuHost.app")
        return
    build = build_importer(cache, "macos", arch)
    shutil.copy2(build / "emuimport", importer)
    run("codesign", "--force", "--sign", "-", importer)
    presentation = build_mac_presentation(cache)
    unity_effekseer.stage_mac(cache, helpers, resources)
    install_mac_players(helpers, resources, cache, presentation)
    install_il2cpp_players(helpers, resources, cache, arch)
    host = mac_host(cache)
    if host is None:
        (app / "Contents/Resources/aether-unity/pack-id").unlink(missing_ok=True)
        if (helpers / "EmuHost.app").is_dir():
            shutil.rmtree(helpers / "EmuHost.app")
        print("AetherUnity: Standalone macOS Mono players staged. Supply AETHER_UNITY_MAC_HOST or AETHER_UNITY_EDITOR to include the 2022.3.62f3 HybridCLR pack.")
        return
    data = host / "Contents/Resources/Data"
    verify_host_assemblies(data)
    if host_version(data) != PACK_VERSION:
        raise ValueError(f"macOS player must match Unity {PACK_VERSION}")
    info = plistlib.loads((host / "Contents/Info.plist").read_bytes())
    executable = host / "Contents/MacOS" / info["CFBundleExecutable"]
    run("lipo", executable, "-verify_arch", arch)
    dest = helpers / "EmuHost.app"
    if dest.exists():
        shutil.rmtree(dest)
    shutil.copytree(host, dest, symlinks=True)
    install_mac_presentation(dest, presentation)
    run("codesign", "--force", "--sign", "-", dest)
    identity = hashlib.sha256(digest(importer).encode())
    for name in ("AetherUnityLauncher", "libAetherUnityPresentation.dylib"):
        identity.update(digest(presentation / name).encode())
    for path in sorted(host.rglob("*")):
        if path.is_file():
            identity.update(os.fsencode(path.relative_to(host)) + b"\0" + digest(path).encode())
    stamp(app / "Contents/Resources/aether-unity", identity.hexdigest())


def extract_host(resources, frameworks):
    ipa = PACKAGE / "dist" / IOS_IPA
    expected = dict((name, checksum) for checksum, name in
                    (line.split() for line in (ipa.parent / "SHA256SUMS").read_text().splitlines()))
    fingerprint = digest(ipa)
    if fingerprint != expected[IOS_IPA]:
        raise ValueError("AetherUnity iOS engine pack checksum mismatch")
    prefixes = {"Payload/EmuHost.app/Data/": resources / "Data",
                "Payload/EmuHost.app/Frameworks/UnityFramework.framework/": frameworks / "UnityFramework.framework"}
    with zipfile.ZipFile(ipa) as archive:
        for member in archive.infolist():
            for prefix, directory in prefixes.items():
                if not member.filename.startswith(prefix) or member.is_dir():
                    continue
                relative = Path(member.filename[len(prefix):])
                if relative.is_absolute() or ".." in relative.parts:
                    raise ValueError("Invalid engine pack path")
                target = directory / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                with archive.open(member) as source, target.open("wb") as output:
                    shutil.copyfileobj(source, output)
    verify_host_assemblies(resources / "Data")
    if host_version(resources / "Data") != PACK_VERSION:
        raise ValueError("Unexpected Unity version inside the iOS engine pack")
    (frameworks / "UnityFramework.framework/UnityFramework").chmod(0o755)
    return fingerprint


def importer_framework(build, directory):
    name = "AetherUnityImport"
    framework = directory / (name + ".framework")
    framework.mkdir()
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    # Load this library only while importing. Keep its C++ and LZ4 symbols
    # private to avoid collisions with the other engines in the Aether binary.
    run("xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios16",
        "-isysroot", sdk, "-dynamiclib", "-Wl,-u,_EmuImportApple", "-Wl,-exported_symbol,_EmuImportApple",
        "-Wl,-u,_EmuImportLegacyMetal", "-Wl,-exported_symbol,_EmuImportLegacyMetal",
        "-Wl,-u,_EmuImportLegacyMetalBundle", "-Wl,-exported_symbol,_EmuImportLegacyMetalBundle",
        "-Wl,-u,_EmuImportMobileBundleFile", "-Wl,-exported_symbol,_EmuImportMobileBundleFile",
        "-Wl,-u,_EmuPrepareVersionResource", "-Wl,-exported_symbol,_EmuPrepareVersionResource",
        "-Wl,-install_name,@rpath/" + name + ".framework/" + name,
        build / "libemuimport.a", build / "libhlslcc.a", build / "liblz4.a", "-lz", "-lobjc", "-o", framework / name)
    info = {"CFBundleIdentifier": "org.aetherkiri.unityimport", "CFBundleExecutable": name,
            "CFBundleName": name, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "CFBundlePackageType": "FMWK", "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "16.0"}
    (framework / "Info.plist").write_bytes(plistlib.dumps(info))
    return framework / name


def offline_steam_framework(directory):
    name = "AetherUnitySteam"
    framework = directory / (name + ".framework")
    framework.mkdir()
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    run("xcrun", "--sdk", "iphoneos", "clang++", "-std=c++17", "-fobjc-arc", "-O2",
        "-target", "arm64-apple-ios16", "-isysroot", sdk, "-dynamiclib", "-framework", "Foundation",
        "-Wl,-install_name,@rpath/" + framework.name + "/" + name,
        PACKAGE / "runtime/apple/steam_offline.mm", PACKAGE / "runtime/desktop/steam_client.cpp", "-o", framework / name)
    props = {"CFBundleIdentifier": "org.aetherkiri.unitysteam", "CFBundleExecutable": name,
             "CFBundleName": name, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
             "CFBundlePackageType": "FMWK", "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "16.0"}
    (framework / "Info.plist").write_bytes(plistlib.dumps(props))
    return framework / name


def ios_cubism_framework(frameworks):
    core = ROOT / "packages/AetherInternal/third_party/cubism/Core/lib/ios/Release-iphoneos/libLive2DCubismCore.a"
    if not core.is_file():
        return None
    name = "AetherUnityCubism"
    framework = frameworks / (name + ".framework")
    framework.mkdir()
    sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    run("xcrun", "--sdk", "iphoneos", "clang++", "-target", "arm64-apple-ios16",
        "-isysroot", sdk, "-dynamiclib", "-Wl,-force_load," + str(core),
        "-Wl,-alias,_csmGetRenderOrders,_csmGetDrawableRenderOrders",
        "-Wl,-install_name,@rpath/" + framework.name + "/" + name, "-o", framework / name)
    props = {"CFBundleIdentifier": "org.aetherkiri.unitycubism", "CFBundleExecutable": name,
             "CFBundleName": name, "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
             "CFBundlePackageType": "FMWK", "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "16.0"}
    (framework / "Info.plist").write_bytes(plistlib.dumps(props))
    return framework / name


def ios_compatibility_framework(cache, frameworks):
    build = cache / "runtime-ios-compat"
    codecs = ROOT / "packages/AetherONScripterYuri/src/onsyuri_libretro/deps"
    run("cmake", "-S", PACKAGE / "runtime", "-B", build, "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
        "-DAETHER_UNITY_COMPONENT=ios-compat", "-DAETHER_UNITY_CODEC_SOURCES=" + str(codecs),
        "-DCMAKE_SYSTEM_NAME=iOS", "-DCMAKE_OSX_SYSROOT=iphoneos", "-DCMAKE_OSX_ARCHITECTURES=arm64",
        "-DCMAKE_OSX_DEPLOYMENT_TARGET=16.0", "-DBUILD_SHARED_LIBS=OFF")
    run("cmake", "--build", build, "--target", "AetherUnityCompatibility", "--parallel", "6")
    name = "AetherUnityCompatibility"
    source, = build.rglob(name + ".framework")
    packaged = frameworks / source.name
    shutil.copytree(source, packaged)
    plist = packaged / "Info.plist"
    info = plistlib.loads(plist.read_bytes())
    info.update(CFBundleName=name, CFBundleSupportedPlatforms=["iPhoneOS"], MinimumOSVersion="16.0")
    plist.write_bytes(plistlib.dumps(info))
    return packaged / name


def attach_ios(project):
    doc = read_project(project)
    objects = doc["objects"]
    _, app = app_target(doc)
    group = objects[objects[doc["rootObject"]]["mainGroup"]]["children"]
    def ident(name):
        return hashlib.sha256(("aether-unity/" + name).encode()).hexdigest()[:24].upper()
    def append(items, value):
        if value not in items:
            items.append(value)
    def attach(name, path, file_type, phase, sign=False):
        ref, build = ident(name), ident(name + "-build")
        objects[ref] = {"isa": "PBXFileReference", "lastKnownFileType": file_type, "path": path, "sourceTree": "SOURCE_ROOT"}
        objects[build] = {"isa": "PBXBuildFile", "fileRef": ref}
        if sign:
            objects[build]["settings"] = {"ATTRIBUTES": ["CodeSignOnCopy", "RemoveHeadersOnCopy"]}
        append(group, ref)
        append(phase["files"], build)
    resources = next(objects[p] for p in app["buildPhases"] if objects[p]["isa"] == "PBXResourcesBuildPhase")
    attach("resources", "Aether/aether-unity", "folder", resources)
    key = ident("frameworks-phase")
    phase = {"isa": "PBXCopyFilesBuildPhase", "buildActionMask": "2147483647", "dstPath": "", "dstSubfolderSpec": "10",
             "name": "Embed AetherUnity Frameworks", "runOnlyForDeploymentPostprocessing": "0", "files": []}
    # Replace references from an earlier export when the engine pack set changes.
    for old in objects.get(key, {}).get("files", []):
        item = objects.pop(old, {})
        ref = item.get("fileRef")
        if ref in group:
            group.remove(ref)
        if ref in objects:
            del objects[ref]
    objects[key] = phase
    append(app["buildPhases"], key)
    frameworks = {p.name for p in (project.parent / "Aether/unity-frameworks").glob("*.framework")}
    for name in sorted(frameworks):
        attach(name, "Aether/unity-frameworks/" + name, "wrapper.framework", phase, True)
    purpose_strings = {}
    if "UnityFramework.framework" in frameworks:
        purpose_strings["NSCameraUsageDescription"] = "Allow Aether to use your camera when an imported game uses a camera feature."
    if "AetherUnity2017.framework" in frameworks:
        purpose_strings["NSLocationWhenInUseUsageDescription"] = "Allow Aether to provide your location to an imported game while you play a location-based feature."
    if purpose_strings:
        configs = objects[app["buildConfigurationList"]]["buildConfigurations"]
        info_paths = {project.parent / objects[key]["buildSettings"]["INFOPLIST_FILE"].strip('"') for key in configs}
        for path in info_paths:
            info = plistlib.loads(path.read_bytes())
            info.update(purpose_strings)
            path.write_bytes(plistlib.dumps(info))
    write_project(project, doc)


def stage_ios(project, cache):
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        resources = Path(tmp) / "aether-unity"
        frameworks = Path(tmp) / "unity-frameworks"
        resources.mkdir()
        frameworks.mkdir()
        if (PACKAGE / "runtime/CMakeLists.txt").is_file():
            fingerprint = extract_host(resources, frameworks)
            binary = importer_framework(build_importer(cache, "ios", "arm64"), frameworks)
            offline = offline_steam_framework(frameworks)
            compatibility = ios_compatibility_framework(cache, frameworks)
            cubism = ios_cubism_framework(frameworks)
            effekseer = unity_effekseer.stage_ios(cache, frameworks, resources)
            for helper in (binary, offline, compatibility, cubism, effekseer):
                if helper:
                    write_ios_privacy_manifest(helper.parent)
            stamp(resources, fingerprint + digest(binary) + digest(offline) + digest(compatibility)
                  + (digest(cubism) if cubism else "") + digest(effekseer))
            stage_players(cache, frameworks, resources)
        for directory in (resources, frameworks):
            target = project.parent / "Aether" / directory.name
            target.parent.mkdir(parents=True, exist_ok=True)
            if target.exists():
                shutil.rmtree(target)
            shutil.move(directory, target)
    attach_ios(project)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--macos-app", type=Path)
    group.add_argument("--ios-project", type=Path)
    parser.add_argument("--arch", default="arm64")
    args = parser.parse_args()
    cache = Path(os.environ.get("AETHER_UNITY_BUILD_CACHE", ROOT / "out/aether-unity")).resolve()
    cache.mkdir(parents=True, exist_ok=True)
    with (cache / ".build.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if args.macos_app:
            stage_mac(args.macos_app.resolve(), cache, args.arch)
        else:
            stage_ios(args.ios_project.resolve(), cache)


if __name__ == "__main__":
    main()
