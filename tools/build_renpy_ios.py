#!/usr/bin/env python3
"""Build the native Ren'Py iOS framework and its optional UIKit integration test.

Inputs are the unmodified official 8.6.2 SDK/Renios ZIP, greenlet 3.5.6 source,
and matching CPython 3.12.8 headers/config. All modifications happen in output.
"""
import argparse
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import zipfile

from renpy_copy import clone

REPO = Path(__file__).resolve().parents[1]
# Match the deployment target of the Aether iOS app.
IOS_MIN_VERSION = "16.0"
LIBRARIES = ("renpython", "renpy", "python3.12", "assimp", "avformat", "avcodec",
             "swscale", "swresample", "avutil", "SDL2_image", "SDL2", "avif", "aom",
             "yuv", "turbojpeg", "png16", "webp", "sharpyuv", "harfbuzz", "brotlidec",
             "brotlicommon", "fribidi", "freetype", "ffi", "ssl", "crypto", "lzma", "bz2", "z")
SDL_ADAPTER_SYMBOLS = ("CreateWindow", "GL_CreateContext", "DestroyWindow", "GetWindowFlags",
                       "GetWindowSize", "GetKeyboardFocus", "ShowWindow", "RaiseWindow",
                       "SetWindowSize", "SetWindowFullscreen", "GL_GetProcAddress")
FRAMEWORKS = ("MetalANGLE", "UIKit", "Foundation", "CoreMotion", "GameController",
              "AVFoundation", "AudioToolbox", "CoreAudio", "CoreGraphics", "CoreVideo",
              "OpenGLES", "QuartzCore", "Security", "SystemConfiguration", "Metal", "StoreKit", "MobileCoreServices", "CoreHaptics", "CoreBluetooth")


def run(command):
    subprocess.run(list(map(str, command)), check=True)


def adapt_review_request(source):
    # Adapt the pinned Renios prototype in the build output, not the SDK ZIP.
    old = '    [SKStoreReviewController requestReview];'
    if "requestReviewInScene:" in source:
        old = """    UIWindow *window = RenpyUIKitGetWindow();
    if (window) {
        [SKStoreReviewController requestReviewInScene:window.windowScene];
    }"""
    if source.count(old) != 1:
        raise ValueError("Unexpected Renios StoreKit review implementation")
    return 'extern void AetherRenpyRequestReview(void);\n' + source.replace(
        old, '    AetherRenpyRequestReview();')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, required=True)
    parser.add_argument("--renios", type=Path, required=True)
    parser.add_argument("--greenlet-source", type=Path, required=True)
    parser.add_argument("--python-include", type=Path, required=True)
    parser.add_argument("--python-config", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--device", action="store_true")
    parser.add_argument("--arch", choices=("arm64", "x86_64"), default="arm64")
    parser.add_argument("--smoke-app", action="store_true")
    parser.add_argument("--legacy-major", choices=("6", "7"))
    args = parser.parse_args()
    major = args.legacy_major
    framework_name = "AetherRenpy" + (major or "")
    sdk_version = {"6": "6.99.14", "7": "7.8.7", None: "8.6.2"}[major]
    prefix = ("RP" + (major or "8")).encode()
    if major:
        libs = tuple("python2.7" if lib == "python3.12" else lib for lib in LIBRARIES if lib != "assimp")
    else:
        libs = tuple(lib.replace("SDL2", "SDL3") for lib in LIBRARIES) + ("webpmux", "webpdemux")
    if args.device and args.arch != "arm64":
        parser.error("iOS devices require arm64")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    sdk = args.sdk.resolve()
    if not major and "8.6.2.26112614" not in (sdk / "renpy/vc_version.py").read_text():
        parser.error("Use the matching Ren'Py 8.6.2 SDK")
    base = output
    if major:
        output = output / ("build-" + major)
    libraries = output / "link-inputs"
    libraries.mkdir(parents=True, exist_ok=True)
    platform = "release" if args.device else "debug"
    with zipfile.ZipFile(args.renios) as archive:
        for name in libs:
            original = output / ("lib" + name + ".fat.a")
            original.write_bytes(archive.read(f"renios/prototype/prebuilt/{platform}/lib{name}.a"))
            target = libraries / ("lib" + name + ".a")
            # Official release archives are thin; simulator archives are fat.
            archs = subprocess.check_output(["xcrun", "lipo", "-archs", str(original)], text=True).split()
            if len(archs) == 1:
                if archs != [args.arch]:
                    parser.error(f"Wrong architecture in {name}: {archs}")
                original.replace(target)
            else:
                run(["xcrun", "lipo", "-thin", args.arch, original, "-output", target])
                original.unlink()
            if name in ("SDL2", "SDL3"):
                data = target.read_bytes()
                for symbol in set(re.findall(rb"_OBJC_CLASS_\$_(SDL\w+)", data)):
                    data = data.replace(symbol + b"\0", prefix + symbol[3:] + b"\0")
                for symbol in SDL_ADAPTER_SYMBOLS + (() if major else ("CreateWindowWithProperties",)):
                    data = data.replace(("_SDL_" + symbol).encode() + b"\0", ("_RNP_" + symbol).encode() + b"\0")
                target.write_bytes(data)
                run(["xcrun", "ranlib", target])
        angle_name = "ios-arm64_armv7" if args.device else "ios-arm64_i386_x86_64-simulator"
        prefix = f"renios/prototype/Frameworks/MetalANGLE.xcframework/{angle_name}/MetalANGLE.framework/"
        angle = output / "Frameworks/MetalANGLE.framework"
        for member in archive.namelist():
            if member.startswith(prefix) and not member.endswith("/"):
                relative = Path(member[len(prefix):])
                if relative.is_absolute() or ".." in relative.parts:
                    raise ValueError("Invalid framework ZIP path")
                target = angle / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.read(member))
        angle_binary = angle / "MetalANGLE"
        angle_archs = subprocess.check_output(["xcrun", "lipo", "-archs", str(angle_binary)], text=True).split()
        if args.arch not in angle_archs:
            parser.error("MetalANGLE does not contain " + args.arch)
        if len(angle_archs) > 1:
            thinned = angle_binary.with_suffix(".thin")
            run(["xcrun", "lipo", "-thin", args.arch, angle_binary, "-output", thinned])
            thinned.replace(angle_binary)
        prototype_sources = {}
        if not major:
            (output / "RenpyUIKit.h").write_bytes(archive.read("renios/prototype/RenpyUIKit.h"))
        for name in ("Log.m", "VideoPlayer.m", "IAPHelper.m"):
            source = output / name
            contents = archive.read("renios/prototype/" + name)
            if name == "IAPHelper.m":
                contents = adapt_review_request(contents.decode("utf-8")).encode("utf-8")
            source.write_bytes(contents)
            prototype_sources[name] = source
    target = f"{args.arch}-apple-ios{IOS_MIN_VERSION}" + ("" if args.device else "-simulator")
    apple_sdk = "iphoneos" if args.device else "iphonesimulator"
    sdkroot = subprocess.check_output(["xcrun", "--sdk", apple_sdk, "--show-sdk-path"], text=True).strip()
    compiler = ["xcrun", "clang++", "-target", target, "-isysroot", sdkroot, "-O2"]
    greenlet = args.greenlet_source.resolve()
    options = ["-x", "c"] if major else ["-std=c++11"]
    src = "greenlet.c" if major else "greenlet.cpp"
    run(compiler + options + ["-fvisibility=hidden", "-I" + str(args.python_include.resolve()),
        "-I" + str(args.python_config.resolve()), "-c", greenlet / "src/greenlet" / src, "-o", output / "greenlet.o"])
    objects = [output / "greenlet.o"]
    for name, source in {"adapter": REPO / "bridge/renpy_runtime/ios_sdl_adapter.mm", **prototype_sources}.items():
        obj = output / (name + ".o")
        defines = ["-DAETHER_RENPY_LEGACY"] if major else []
        run(compiler + defines + ["-fobjc-arc", "-fmodules", "-fmodules-cache-path=" + str(output / "modules"), "-c", source, "-o", obj])
        objects.append(obj)
    framework = base / "Frameworks" / (framework_name + ".framework")
    framework.mkdir(parents=True, exist_ok=True)
    (framework / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"org.aether.renpy.runtime" + (major or ""),
        "CFBundleName":framework_name, "CFBundleExecutable":framework_name, "CFBundlePackageType":"FMWK",
        "CFBundleVersion":sdk_version, "CFBundleShortVersionString":sdk_version, "MinimumOSVersion": IOS_MIN_VERSION,
        "CFBundleSupportedPlatforms":["iPhoneOS" if args.device else "iPhoneSimulator"]}))
    link = ["xcrun", "--sdk", apple_sdk, "swiftc", "-target", target, "-sdk", sdkroot,
        "-swift-version", "6", "-O", "-parse-as-library", "-emit-library", "-module-name", framework_name,
        REPO / "bridge/renpy_runtime/ios_review.swift",
        "-Xlinker", "-install_name", "-Xlinker", f"@rpath/{framework_name}.framework/{framework_name}",
        "-Xlinker", "-rpath", "-Xlinker", "@loader_path/..",
        "-o", framework / framework_name, *objects, "-L" + str(libraries), "-F" + str(output / "Frameworks")]
    link += ["-l" + name for name in libs]
    for name in FRAMEWORKS:
        link += ["-framework", name]
    run(link + ["-lc++", "-liconv", "-lresolv"])
    if major:
        return
    runtime = output / "renpy-runtime"
    for name in ("renpy", "lib/python3.12"):
        shutil.copytree(sdk / name, runtime / name, copy_function=clone, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns("__pycache__"))
    for name in ("renpy.py", "LICENSE.txt"):
        destination = runtime / name
        if destination.exists(): destination.unlink()
        clone(sdk / name, destination)
    shutil.copytree(greenlet / "src/greenlet", runtime / "lib/python3.12/site-packages/greenlet", copy_function=clone,
                    dirs_exist_ok=True, ignore=shutil.ignore_patterns("__pycache__", "tests", "*.c", "*.cpp", "*.h", "platform"))
    notices = runtime / "licenses/greenlet"
    notices.mkdir(parents=True, exist_ok=True)
    for name in ("LICENSE", "LICENSE.PSF"):
        shutil.copy2(greenlet / name, notices / name)
    (runtime / "AETHER_NATIVE_SDK.txt").write_text(
        "Ren'Py 8.6.2.26112614, Python 3.12.8, greenlet 3.5.6. Native iOS embedding.\n"
        "SDK SDL Objective-C names isolated; selected SDL window entry points adapted.\n"
        "Sources: https://github.com/renpy/renpy https://github.com/renpy/renpy-build https://github.com/python-greenlet/greenlet\n"
        "Rebuild and relink with tools/build_renpy_ios.py and bridge/renpy_runtime/ios_sdl_adapter.mm.\n")
    if args.smoke_app:
        app = output / "RenpyNativeSmoke.app"
        app.mkdir(exist_ok=True)
        for name in ("Frameworks", "renpy-runtime"):
            shutil.copytree(output / name, app / name, copy_function=clone, dirs_exist_ok=True)
        for name in ("host.py", "overlay.rpy", "embedded.py", "session.py"):
            shutil.copy2(REPO / "apps/godot_app/renpy_runtime" / name, app / name)
        shutil.copytree(REPO / "tests/fixtures/renpy_host", app / "fixture", copy_function=clone, dirs_exist_ok=True)
        shutil.copy2(sdk / "sdk-fonts/SourceHanSansLite.ttf", app / "fixture/game/probe.ttf")
        shutil.copy2(sdk / "sdk-fonts/SourceHanSansLite.ttf", app / "font.ttf")
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier":"org.aether.tests.renpy.ios",
            "CFBundleName":"Aether Renpy Native Test", "CFBundleExecutable":"RenpyNativeSmoke", "CFBundlePackageType":"APPL",
            "CFBundleVersion":"1", "CFBundleShortVersionString":"1.0", "MinimumOSVersion": IOS_MIN_VERSION, "UIDeviceFamily":[1, 2],
            "UIApplicationSceneManifest":{"UIApplicationSupportsMultipleScenes":False,
                "UISceneConfigurations":{"UIWindowSceneSessionRoleApplication":[{"UISceneDelegateClassName":"RenpySmokeScene"}]}},
            "UIRequiresFullScreen":True, "UIApplicationSupportsIndirectInputEvents":True,
            "UISupportedInterfaceOrientations":["UIInterfaceOrientationLandscapeLeft", "UIInterfaceOrientationLandscapeRight"]}))
        defines = ["-DAETHER_RENPY_LEGACY"] if major else []
        run(compiler + defines + ["-fobjc-arc", "-std=c++17", "-I" + str(REPO / "bridge/godot_extension/src"),
            REPO / "tests/renpy_mobile/ios_host_smoke.mm", REPO / "bridge/godot_extension/src/renpy_native_ios.mm",
            "-o", app / "RenpyNativeSmoke", "-framework", "UIKit", "-framework", "Foundation", "-framework", "QuartzCore", "-framework", "CoreGraphics",
            "-Wl,-rpath,@executable_path/Frameworks"])
        for name in (app / "Frameworks").glob("*.framework"):
            run(["codesign", "--force", "--sign", "-", name])
        run(["codesign", "--force", "--sign", "-", app])
    print(output)


if __name__ == "__main__":
    main()
