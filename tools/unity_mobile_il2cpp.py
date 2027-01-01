"""Common mobile player matrix, script runtime and iOS ABI binding."""
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

RUNTIME = Path(__file__).resolve().parents[1] / "packages/AetherUnity/runtime"
MANIFEST = RUNTIME / "il2cpp/sdk/players.json"
LICENSES = ("Blink-LICENSE.txt", "Dyncall-LICENSE.txt", "BearSSL-LICENSE.txt", "stb_vorbis-LICENSE.txt")
ANDROID_LICENSES = LICENSES + ("SLJIT-LICENSE.txt",)
VM_NAME = "AetherUnityIL2CPP"
BRIDGE_NAME = "AetherUnityScripting"


def players():
    manifest = json.loads(MANIFEST.read_bytes())
    releases, aliases = manifest["releases"], manifest["aliases"]
    if not releases or set(aliases) & set(releases) or not set(aliases.values()) <= set(releases):
        raise ValueError("Invalid Unity IL2CPP version aliases")
    for version, row in releases.items():
        if not (RUNTIME / f"il2cpp/sdk/bindings-{version}.tsv.gz").is_file():
            raise ValueError(f"Missing Unity engine bindings for {version}")
        if not all(row.get(key) for key in ("mac", "ios", "android", "revision")):
            raise ValueError(f"Incomplete Unity SDK record for {version}")
    return releases, aliases


def build_vm(cache, resources, ndk=None):
    platform = "android" if ndk else "ios"
    build = cache / ("il2cpp-" + platform + "-arm64")
    if ndk:
        flags = ["-DCMAKE_TOOLCHAIN_FILE=" + str(ndk / "build/cmake/android.toolchain.cmake"),
                 "-DANDROID_ABI=arm64-v8a", "-DANDROID_PLATFORM=android-26", "-DANDROID_STL=c++_static"]
    else:
        flags = ["-DCMAKE_SYSTEM_NAME=iOS", "-DCMAKE_OSX_SYSROOT=iphoneos",
                 "-DCMAKE_OSX_ARCHITECTURES=arm64", "-DCMAKE_OSX_DEPLOYMENT_TARGET=16.0"]
    subprocess.run(["cmake", "-S", RUNTIME, "-B", build, "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
                    "-DAETHER_UNITY_COMPONENT=il2cpp", "-DBUILD_TESTING=OFF", *flags], check=True)
    subprocess.run(["cmake", "--build", build, "--target", "aether_unity_gameassembly", "--parallel", "6"], check=True)
    licenses = ANDROID_LICENSES if ndk else LICENSES
    for name in licenses:
        shutil.copy2(build / name, resources / name)
    return build / ("libil2cpp.so" if ndk else "GameAssembly.dylib")


def write_ios_privacy_manifest(framework):
    # Only declare APIs the component uses. The scripting dispatcher only
    # forwards calls to a backend, which ships its own required-reason entries.
    name = framework.stem
    privacy = {"NSPrivacyTracking": False}
    reasons = []
    if name in (VM_NAME, "AetherUnityImport", "AetherUnityEffekseer"):
        reasons.append(("SystemBootTime", "35F9.1"))  # elapsed time
    if name in (VM_NAME, "AetherUnityImport"):
        reasons.extend([("DiskSpace", "E174.1"),  # capacity before writes
                        ("FileTimestamp", "C617.1")])  # game files in the app container
    if reasons:
        privacy["NSPrivacyAccessedAPITypes"] = [
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategory" + category,
             "NSPrivacyAccessedAPITypeReasons": [reason]} for category, reason in reasons
        ]
    (framework / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(privacy))


def framework(frameworks, name):
    path = frameworks / (name + ".framework")
    path.mkdir()
    info = {"CFBundleIdentifier": "org.aetherkiri." + name.lower(), "CFBundleName": name,
            "CFBundleExecutable": name, "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
            "CFBundlePackageType": "FMWK", "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "16.0"}
    (path / "Info.plist").write_bytes(plistlib.dumps(info))
    write_ios_privacy_manifest(path)
    return path / name


def ios_vm(cache, frameworks, resources):
    binary = framework(frameworks, VM_NAME)
    shutil.copy2(build_vm(cache, resources), binary)
    subprocess.run(["install_name_tool", "-id", f"@rpath/{VM_NAME}.framework/{VM_NAME}", binary], check=True)
    return binary


def ios_api(path):
    symbols = subprocess.check_output(["xcrun", "nm", "-gjU", path], text=True)
    return set(re.findall(r"^_(il2cpp_\w+)$", symbols, re.MULTILINE))


def ios_dispatch(frameworks, mono, vm):
    # A player that supports both scripting backends links only their common
    # API. Binding before loading the player avoids guessing C ABI signatures.
    # All code is linked and signed at build time. Only the targets are data.
    names = sorted(ios_api(mono) & ios_api(vm))
    if not {"il2cpp_init", "il2cpp_runtime_invoke", "il2cpp_add_internal_call"} <= set(names):
        raise ValueError("Incomplete mobile Unity scripting ABI")
    output = framework(frameworks, BRIDGE_NAME)
    with tempfile.TemporaryDirectory(dir=frameworks) as work:
        code = Path(work) / "dispatch.c"
        asm = Path(work) / "dispatch.S"
        code.write_text('''#include <dlfcn.h>
#include <string.h>
static const char *const names[] = {''' + ",".join(map(json.dumps, names)) + '''};
#define COUNT (sizeof(names)/sizeof(*names))
__attribute__((visibility("hidden"))) void *targets[COUNT];
const char *AetherUnityBindScripting(void *handle) {
    void *resolved[COUNT];
    for (unsigned i = 0; i < COUNT; i++)
        if (!(resolved[i] = dlsym(handle, names[i]))) return names[i];
    if (targets[0] && memcmp(targets, resolved, sizeof(targets))) return "Unity backend already active";
    memcpy(targets, resolved, sizeof(targets));
    return NULL;
}
''')
        # x16 is the AArch64 intra-procedure-call scratch register. Tail
        # branches preserve x8 for structure returns and all FP arguments.
        asm.write_text(".text\n" + "".join(f""".p2align 2
.globl _{name}
_{name}:
    adrp x16, _targets@PAGE
    add x16, x16, _targets@PAGEOFF
    ldr x16, [x16, #{index * 8}]
    br x16
""" for index, name in enumerate(names)))
        subprocess.run(["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios16",
                        "-O2", "-dynamiclib", "-Wl,-install_name,@rpath/" + output.parent.name + "/" + output.name,
                        code, asm, "-o", output], check=True)
    return output


def verify_ios_dispatch(player):
    # A new SDK must not silently bind missing functions to Mono when
    # executing GameAssembly. The checked scene helper is not a script API.
    table = subprocess.check_output(["xcrun", "nm", "-gum", player], text=True)
    bindings = [line for line in table.splitlines() if re.search(r" _il2cpp_\w+\b", line)]
    if not bindings or any(f"(from {BRIDGE_NAME})" not in line for line in bindings):
        raise ValueError(f"Incorrect dual-backend script bindings in {player.name}")


def version_map():
    releases, aliases = players()
    return {**{v: v for v in releases}, **aliases}
