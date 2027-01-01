"""Stage the built-in arm64 Mono and IL2CPP players into the Godot Android Gradle template."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
import zipfile

from unity_cubism import cubism_archive
import unity_mobile_il2cpp as mobile
import unity_effekseer
from stage_aether_unity import compiler_source, digest
from unity_legacy_sdk import checksum_id, download, extract_pkg

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = ROOT / "packages/AetherUnity/runtime"
HOST = ROOT / "bridge/unity_runtime"
PROFILE = "mono-desktop-profile-2022.3.62f2.zip"
PROFILE_SHA = "42b808f2ad8c97161ffeec96e9831371c1da227b53e52d1665706462b3208dc5"
PLAYERS = {
    # 2017.4.8f1 only shipped a 32-bit Android player. The 2017.4.16 patch
    # supports arm64 and retains the on-disk player class layouts used by 4.8.
    "2017.4.8f1": ("2017.4.16f1", "7f7bdd1ef02b", "93c7220bb0978fb564ef81a6d0c88f0f1b8d9c8ffec9b3eacd6c6eba18f7f764", "exe"),
    "2018.2.19f1": ("2018.2.19f1", "06990f28ba00", "8f776778c8aef511ce24308d88cd1cb427ed4d8e6028b83e739c53112eb9e0f1", "exe"),
}


# The private SDK catalog owns the deployment targets. Keep this module
# importable for builds where Unity has been omitted altogether.
CATALOG = json.loads(mobile.MANIFEST.read_bytes()) if mobile.MANIFEST.is_file() else {}
ANDROID = CATALOG.get("android", {})
REDIRECTS = ANDROID.get("redirects", {})
for _version in ANDROID.get("mono", []):
    if _version not in PLAYERS:
        _row = CATALOG["releases"][_version]
        PLAYERS[_version] = (_version, _row["revision"], _row["android"], "pkg")


def player_modules():
    releases, _ = mobile.players()
    modules = dict(PLAYERS)
    for version, row in releases.items():
        if version in REDIRECTS:
            continue
        if version in modules and modules[version][:2] != (version, row["revision"]):
            raise ValueError(f"Cannot share Unity player {version} with a different SDK revision")
        modules.setdefault(version, (version, row["revision"], row["android"], "pkg"))
    if set(modules) & REDIRECTS.keys() or not set(REDIRECTS.values()) <= set(modules):
        raise ValueError("Invalid Unity Android player targets")
    return modules


def version_map(mono=False):
    if mono:
        result = {v: v for v in PLAYERS}
        result.update((v, target) for v, target in REDIRECTS.items() if target in PLAYERS)
        return result
    sources = {**mobile.version_map(), **REDIRECTS}
    return {name: REDIRECTS.get(target, target) for name, target in sources.items()}


def android_lib_tag(version):
    if version == "2017.4.8f1":
        return "2017"
    if version == "2018.2.19f1":
        return "2018"
    return version.split("f", 1)[0].replace(".", "_")


def verify_scripting_exports(libs, nm, *, mono=False):
    # Android players resolve the C API by name at startup. Missing entries
    # would otherwise only be noticed after launching this particular SDK.
    library = "libil2cpp.so" if mono else "libaetherunityil2cpp.so"
    symbols = subprocess.check_output([nm, "-D", "--defined-only", "-j", libs / library])
    exports = set(symbols.splitlines())
    releases = PLAYERS if mono else mobile.players()[0].keys() - REDIRECTS.keys()
    for version in releases:
        player = libs / f"libaetherunity{android_lib_tag(version)}unity.so"
        required = set(re.findall(rb"\0(il2cpp_[a-zA-Z0-9_]+)(?=\0)", player.read_bytes()))
        required.discard(b"il2cpp_data")
        if b"il2cpp_init" not in required:
            raise ValueError(f"Missing Android scripting API for Unity {version}")
        missing = sorted(name.decode("ascii") for name in required - exports)
        if missing:
            raise ValueError(f"Missing Android interpreter exports for Unity {version} in {library}: {', '.join(missing)}")


LIBRARIES = ["libaetherunityil2cpp.so", "libemuimport.so", "libil2cpp.so", "libaetherunitycompat.so", "libaethereffekseer.so"]
NS = "{http://schemas.android.com/apk/res/android}"


def run(*args, env=None):
    subprocess.run(args, check=True, env=env)


def android_tools(sdk):
    def latest(paths):
        return max(paths, key=lambda p: tuple(int(v) for v in p.name.split(".")))
    build = latest(p for p in (sdk / "build-tools").iterdir() if all(v.isdigit() for v in p.name.split(".")) and (p / "d8").is_file())
    platform = max((p for p in (sdk / "platforms").glob("android-*") if p.name[8:].isdigit()), key=lambda p: int(p.name[8:]))
    return build, platform / "android.jar"


def bundle_stream(work, managed):
    # Compile against the shipped Mono profile and player, never a game's assemblies.
    with zipfile.ZipFile(RUNTIME.parent / "dist" / PROFILE) as profile:
        core = profile.extract("mscorlib.dll", work)
    version, directory = subprocess.check_output(["dotnet", "--list-sdks"], text=True).splitlines()[-1].split(" [", 1)
    compiler = Path(directory.rstrip("]")) / version / "Roslyn/bincore/csc.dll"
    dll = work / "AetherUnityStreams.dll"
    subprocess.run(["dotnet", compiler, "-noconfig", "-nostdlib+", "-nologo", "-optimize+",
                    "-deterministic+", "-target:library", f"-out:{dll}", f"-r:{core}",
                    f"-r:{managed / 'UnityEngine.AssetBundleModule.dll'}",
                    f"-r:{managed / 'UnityEngine.CoreModule.dll'}",
                    RUNTIME / "android/bridge/BundleStream.cs"], check=True)
    return dll


def sdk_pack(cache, assets, libs, sdk, name, recipe):
    version, revision, checksum, kind = player_modules()[name]
    output = assets / name
    output.mkdir()
    with tempfile.TemporaryDirectory(dir=cache) as tmp:
        work = Path(tmp)
        if kind == "pkg":
            package = download(cache, revision, f"MacEditorTargetInstaller/UnitySetup-Android-Support-for-Editor-{version}.pkg", checksum)
            extract_pkg(package, work, (
                "*Variations/il2cpp/Release/Classes/classes.jar",
                "*Variations/il2cpp/Release/Libs/arm64-v8a/*.so",
                "*Variations/il2cpp/Managed/UnityEngine*.dll",
                "*Data/unity default resources",
                "*Data/Resources/unity default resources",
            ))
        else:
            seven = shutil.which("7zz") or shutil.which("7z")
            if not seven:
                raise RuntimeError("7-Zip is required to extract Unity Android build modules")
            package = download(cache, revision, f"TargetSupportInstaller/UnitySetup-Android-Support-for-Editor-{version}.exe", checksum)
            prefix = "*/Variations/il2cpp/"
            run(seven, "x", "-y", "-bso0", "-bsp0", "-o" + tmp, package, prefix + "Release/Classes/classes.jar",
                prefix + "Release/Libs/arm64-v8a/*.so", prefix + "Managed/UnityEngine*.dll", "*/Data/unity default resources")
        kit, = [p.parents[2] for p in work.rglob("Variations/il2cpp/Release") if p.is_dir()]
        variation = kit / "Variations/il2cpp"
        player = variation / "Release"
        tag = android_lib_tag(name)
        for lib in ("main", "unity"):
            shutil.copy2(player / f"Libs/arm64-v8a/lib{lib}.so", libs / f"libaetherunity{tag}{lib}.so")
        classes = player / "Classes/classes.jar"
        # Android 16 QPR2 added a ServiceConnection default callback. Replace
        # Unity's outdated default-method bridge with the compatible implementation.
        patched_classes = work / "player-classes.jar"
        removed_bridge = False
        removed_hfp = False
        with zipfile.ZipFile(classes) as source, zipfile.ZipFile(patched_classes, "w", zipfile.ZIP_DEFLATED) as target:
            for item in source.infolist():
                if item.filename.startswith("bitter/jnibridge/JNIBridge") or item.filename == "bitter/jnibridge/a.class":
                    removed_bridge = True
                    continue
                if name == "2020.3.48f1" and item.filename.startswith("com/unity3d/player/HFPStatus"):
                    removed_hfp = True
                    continue
                target.writestr(item, source.read(item.filename))
        if not removed_bridge:
            raise ValueError(f"{version} has no Unity JNI bridge to replace")
        if name == "2020.3.48f1" and not removed_hfp:
            raise ValueError(f"{version} has no HFP status implementation to patch")
        bt, platform = android_tools(sdk)
        compiled = work / "classes"
        compiled.mkdir()
        bridge_sources = [HOST / "android/bitter/jnibridge/JNIBridge.java", RUNTIME / "android/bridge/IL2CPPPlayer.java"]
        if name in PLAYERS:
            # Unity 6 separates the player from its FrameLayout. Build the
            # appropriate Java adapter together with each SDK's own classes.
            adapter = "unity6" if name.startswith("6000.") else "legacy"
            bridge_sources.extend([RUNTIME / "android/bridge/LegacyPlayerActivity.java",
                                   RUNTIME / "android/bridge" / adapter / "MonoPlayer.java"])
        if name == "2020.3.48f1":
            bridge_sources.append(RUNTIME / "android/bridge/HFPStatus.java")
        run("javac", "-encoding", "UTF-8", "-source", "8", "-target", "8", "-classpath", os.pathsep.join(map(str, (platform, patched_classes))),
            "-d", compiled, *bridge_sources)
        # These SDK jars predate Java's mandatory stack-map frames. D8 rebuilds
        # them and otherwise repeats the same warning for every method in CI.
        dex = subprocess.run([bt / "d8", "--min-api", "26", "--lib", platform, "--output",
                              output / "player.jar", patched_classes, *sorted(compiled.rglob("*.class"))],
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if dex.returncode:
            sys.stderr.write(dex.stdout)
            dex.check_returncode()
        managed = sorted((variation / "Managed").glob("UnityEngine*.dll"))
        if name in PLAYERS and not any(p.name == "UnityEngine.CoreModule.dll" for p in managed):
            raise ValueError(f"{version} has no managed Android bindings")
        with zipfile.ZipFile(output / "data.zip", "w", zipfile.ZIP_DEFLATED) as z:
            defaults = kit / "Data/unity default resources"
            if not defaults.is_file():
                defaults = kit / "Data/Resources/unity default resources"
            z.write(defaults, defaults.relative_to(kit / "Data").as_posix())
            if name in PLAYERS:
                for file in managed:
                    z.write(file, "Managed/" + file.name)
            if version in ("2019.4.40f1", "2020.3.48f1"):
                stream = bundle_stream(work, variation / "Managed")
                z.write(stream, "Managed/" + stream.name)
                recipe += digest(stream)
        hfp_compat = digest(RUNTIME / "android/bridge/HFPStatus.java") if name == "2020.3.48f1" else ""
        stamp = hashlib.sha256((checksum_id(checksum) + recipe + hfp_compat + digest(output / "player.jar")).encode()).hexdigest()
        (output / "pack-id").write_text(stamp + "\n")
        # Extracted SDK modules can exceed 2 GB each. Keep only the selected player.
        if kind == "pkg":
            package.unlink(missing_ok=True)


def native(cache, ndk, prefix, libs):
    flags = ["-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release", "-DCMAKE_TOOLCHAIN_FILE=" + str(ndk / "build/cmake/android.toolchain.cmake"),
             "-DANDROID_ABI=arm64-v8a", "-DANDROID_PLATFORM=android-26", "-DANDROID_STL=c++_static",
             "-DCMAKE_FIND_ROOT_PATH=" + str(prefix), "-DCMAKE_PREFIX_PATH=" + str(prefix)]
    env = dict(os.environ, PKG_CONFIG_PATH="", PKG_CONFIG_LIBDIR=os.pathsep.join(str(prefix / p) for p in ("lib/pkgconfig", "share/pkgconfig")))
    tools, = (ndk / "toolchains/llvm/prebuilt").glob("*/bin")
    for name, source, extra in [
        ("emuimport", RUNTIME, ["-DHLSLCC=" + str(compiler_source(cache)), "-DAETHER_UNITY_ANDROID_BRIDGE=" + str(HOST),
                                "-DLIBLZMA_INCLUDE_DIR=" + str(prefix / "include"), "-DLIBLZMA_LIBRARY=" + str(prefix / "lib/liblzma.a")]),
        ("aetherunitycompat", RUNTIME / "android", [])]:
        build = cache / ("android-native-" + name)
        run("cmake", "-S", source, "-B", build, *flags, *extra, env=env)
        run("cmake", "--build", build, "--target", name, "--parallel", "6", env=env)
        library = "lib" + name + ".so"
        run(tools / "llvm-strip", "--strip-unneeded", "-o", libs / library, build / library)
    run(sys.executable, RUNTIME / "android/build_mono.py", "--cache", cache, "--ndk", ndk,
        "--api", RUNTIME / "android/sdk-api", "--importer", libs / "libemuimport.so", "--output", libs / "libil2cpp.so")
    cubism = cubism_archive("android")
    if cubism is not None:
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            shim = Path(tmp) / "cubism_alias.c"
            shim.write_text(
                "extern const int *csmGetRenderOrders(const void *model);\n"
                '__attribute__((visibility("default"))) const int *csmGetDrawableRenderOrders(const void *model) {\n'
                "    return csmGetRenderOrders(model);\n"
                "}\n"
            )
            unstripped = Path(tmp) / "libLive2DCubismCore.so"
            run(tools / "aarch64-linux-android26-clang", "-O2", "-fPIC", "-shared",
                "-Wl,-soname,libLive2DCubismCore.so,-z,defs,-z,max-page-size=16384",
                shim, "-Wl,--whole-archive", cubism, "-Wl,--no-whole-archive", "-llog", "-lm", "-o", unstripped)
            run(tools / "llvm-strip", "--strip-unneeded", "-o", libs / "libLive2DCubismCore.so", unstripped)


def configure(build, enabled):
    manifest = build / "src/main/AndroidManifest.xml"
    ET.register_namespace("android", NS[1:-1])
    ET.register_namespace("tools", "http://schemas.android.com/tools")
    tree = ET.parse(manifest)
    app = tree.getroot().find("application")
    activity = "org.aether.unity.UnityGameActivity"
    for item in app.findall("activity"):
        if item.get(NS + "name") == activity: app.remove(item)
    script = build / "aether_unity.gradle"
    marker = "apply from: 'aether_unity.gradle'"
    gradle = build / "build.gradle"
    body = gradle.read_text().replace("\n" + marker, "").rstrip() + "\n"
    if enabled:
        # Keep the Godot activity started while Unity has focus. Its render
        # thread supplies the controls overlay until the app actually stops.
        node = ET.SubElement(app, "activity", {
            NS+"name": activity, NS+"process": ":aether_unity", NS+"exported": "false",
            NS+"screenOrientation": "behind", NS+"resizeableActivity": "false",
            NS+"theme": "@android:style/Theme.Translucent.NoTitleBar.Fullscreen",
            NS+"configChanges": "density|fontScale|keyboard|keyboardHidden|layoutDirection|locale|mcc|mnc|navigation|orientation|screenLayout|screenSize|smallestScreenSize|touchscreen|uiMode"})
        ET.SubElement(node, "meta-data", {NS+"name":"unityplayer.UnityActivity", NS+"value":"true"})
        def quoted(path):
            return "'" + str(path).replace("\\", "\\\\").replace("'", "\\'") + "'"
        # UnityPlayer looks up this string by name when creating the game view.
        script.write_text("android.defaultConfig.resValue 'string', 'game_view_content_description', 'Game view'\n"
                          "android.sourceSets.main.java.srcDir " + quoted(HOST / "android") + "\n"
                          "android.sourceSets.main.assets.srcDir file('aether_unity/assets')\n"
                          "android.sourceSets.main.jniLibs.srcDir file('aether_unity/jni')\n"
                          "android.packagingOptions.jniLibs.useLegacyPackaging = true\n"
                          "android.buildTypes.release.proguardFile " + quoted(HOST / "android/aether.pro") + "\n")
        body += "\n" + marker + "\n"
    else:
        script.unlink(missing_ok=True)
    gradle.write_text(body)
    tree.write(manifest, encoding="utf-8", xml_declaration=True)


def stage(build, cache, sdk, ndk, prefix):
    dest = build / "aether_unity"
    if not (RUNTIME / "android/build_mono.py").exists():
        if dest.exists(): shutil.rmtree(dest)
        configure(build, False)
        return
    cache.mkdir(parents=True, exist_ok=True)
    profile = RUNTIME.parent / "dist" / PROFILE
    if digest(profile) != PROFILE_SHA: raise ValueError("Incorrect Android Mono profile")
    with tempfile.TemporaryDirectory(dir=build) as tmp:
        next_pack = Path(tmp) / "pack"
        assets = next_pack / "assets/aether-unity"
        libs = next_pack / "jni/arm64-v8a"
        assets.mkdir(parents=True); libs.mkdir(parents=True)
        native(cache, ndk, prefix, libs)
        vm = mobile.build_vm(cache, assets, ndk)
        tools, = (ndk / "toolchains/llvm/prebuilt").glob("*/bin")
        run(tools / "llvm-strip", "--strip-unneeded", "-o", libs / "libaetherunityil2cpp.so", vm)
        shutil.copy2(profile, assets / "profile.zip")
        (assets / "profile-id").write_text(PROFILE_SHA)
        shutil.copy2(RUNTIME / "android/Unity-Builtin-Shaders-LICENSE.txt", assets / "Unity-Builtin-Shaders-LICENSE.txt")
        unity_effekseer.extract(cache, assets, unity_effekseer.ANDROID_ARM64, libs / "libaethereffekseer.so")
        recipe = digest(HOST / "android/GameImport.java") + digest(libs / "libemuimport.so") + PROFILE_SHA
        for version in player_modules():
            print("Staging Unity Android", version, flush=True)
            sdk_pack(cache, assets, libs, sdk, version, recipe)
        verify_scripting_exports(libs, tools / "llvm-nm")
        verify_scripting_exports(libs, tools / "llvm-nm", mono=True)
        write_player_catalog(assets)
        if dest.exists(): dest.rename(Path(tmp) / "previous")
        next_pack.rename(dest)
    configure(build, True)


def write_player_catalog(assets):
    for marker, targets in (("il2cpp-sdk", version_map()), ("mono", version_map(mono=True))):
        for name, version in targets.items():
            if not (assets / version / "pack-id").is_file():
                raise ValueError(f"Missing Android native player {version}")
            (assets / name).mkdir(exist_ok=True)
            (assets / name / marker).write_text(version)


def verify(apk):
    with zipfile.ZipFile(apk) as z:
        libs = LIBRARIES + [f"libaetherunity{android_lib_tag(v)}{lib}.so" for v in player_modules() for lib in ("main", "unity")]
        for lib in libs:
            if z.getinfo("lib/arm64-v8a/" + lib).file_size < 4096: raise ValueError("Incomplete library " + lib)
        for name in player_modules():
            for item in ("pack-id", "player.jar", "data.zip"):
                if not z.getinfo(f"assets/aether-unity/{name}/{item}").file_size: raise ValueError("Empty player component")
        base = "assets/aether-unity/"
        if z.read(base + "profile-id").decode().strip() != PROFILE_SHA:
            raise ValueError("Missing Mono profile identity")
        packaged = {Path(n).name for n in z.namelist() if n.startswith("lib/arm64-v8a/") and
                    re.fullmatch(r"libaetherunity[0-9_]+(?:unity|main)\.so", Path(n).name)}
        if packaged != set(libs) - set(LIBRARIES):
            raise ValueError("Unexpected Android Unity native libraries")
        targets = version_map()
        for marker, expected in (("il2cpp-sdk", targets), ("mono", version_map(mono=True)), ("pack-id", player_modules())):
            found = {p[len(base):].split("/")[0] for p in z.namelist()
                     if p.startswith(base) and p.endswith("/" + marker)}
            if found != set(expected):
                raise ValueError("Unexpected Android player set for " + marker)
        if any(p.lower().endswith(("/gameassembly.dll", "/global-metadata.dat")) for p in z.namelist()):
            raise ValueError("Found imported IL2CPP game data in the APK")
        for name, target in targets.items():
            if z.read(base + name + "/il2cpp-sdk").decode() != target:
                raise ValueError(f"Incorrect IL2CPP SDK for {name}")
        for name, version in version_map(mono=True).items():
            if z.read(base + name + "/mono").decode() != version:
                raise ValueError(f"Incorrect Mono SDK for {name}")
        for license_name in mobile.ANDROID_LICENSES:
            if not z.getinfo(base + license_name).file_size:
                raise ValueError("Missing " + license_name)
        if not z.getinfo("assets/aether-unity/Effekseer-LICENSE.txt").file_size:
            raise ValueError("Missing Effekseer license")
        if hashlib.sha256(z.read("assets/aether-unity/profile.zip")).hexdigest() != PROFILE_SHA:
            raise ValueError("Wrong class library in exported APK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", type=Path, metavar="APK")
    for name in ("build-dir", "cache", "sdk", "ndk", "prefix"):
        parser.add_argument("--" + name, type=Path)
    a = parser.parse_args()
    if a.verify: verify(a.verify)
    elif all((a.build_dir, a.cache, a.sdk, a.ndk, a.prefix)):
        stage(*(p.resolve() for p in (a.build_dir, a.cache, a.sdk, a.ndk, a.prefix)))
    else: parser.error("supply --verify APK or all five staging paths")
