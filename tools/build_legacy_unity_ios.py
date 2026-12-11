"""Link a versioned arm64 Unity framework from the official iOS Build Support SDK."""
import concurrent.futures
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

from unity_legacy_sdk import RELEASES, arm64_uuid, sha256
from stage_ios_game_import import app_target, read_project

HOST = Path(__file__).resolve().parents[1] / "bridge/unity_runtime/legacy_ios_host.mm"
WEBVIEW = HOST.with_name("legacy_ios_webview.mm")
BCDEC = Path(__file__).resolve().parents[1] / "packages/AetherUnity/_poc/native/emuimport/bcdec.h"


def command(args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise RuntimeError(result.stdout[-4500:])


def generate_registration(archive, destination):
    # The SDK template contains empty test registrations. Unity's build pipeline
    # normally generates these entry points after stripping a game's assemblies.
    # An imported game can reference any binding in this version of the player.
    symbols = subprocess.check_output(["xcrun", "nm", "-gjU", archive], stderr=subprocess.DEVNULL, text=True)
    functions = set()
    for line in symbols.splitlines():
        match = re.fullmatch(r"__Z(\d+)(Register(?:Module_|_)[A-Za-z_0-9]+)v", line)
        if match and len(match[2]) == int(match[1]):
            functions.add(match[2])
    modules = sorted(n for n in functions if n.startswith("RegisterModule_"))
    bindings = sorted(functions.difference(modules))
    if "RegisterModule_Core" not in modules or not any(n.startswith("Register_UnityEngine_Transform_") for n in bindings):
        raise ValueError(f"Missing Unity module or scripting registrations in {archive}")
    modules.remove("RegisterModule_Core")
    modules.insert(0, "RegisterModule_Core")
    with destination.open("w") as output:
        for name in [*modules, *bindings, "RegisterAllClassesGranular", "RegisterStaticallyLinkedModuleClasses"]:
            output.write(f"extern void {name}();\n")
        groups = {
            "RegisterAllClasses": ["RegisterAllClassesGranular"],
            "InvokeRegisterStaticallyLinkedModuleClasses": ["RegisterStaticallyLinkedModuleClasses"],
            "RegisterStaticallyLinkedModulesGranular": modules,
            "RegisterAllStrippedInternalCalls": bindings,
            "RegisterMonoModules": [],
        }
        for name, calls in groups.items():
            output.write(f"void {name}() {{\n")
            for target in calls:
                output.write(f"    {target}();\n")
            output.write("}\n")


def adapt_render_surface(source):
    # Change only the selectors used by Unity's native render-target allocator.
    def literal(name):
        return f'[{len(name) + 1} x i8] c"{name}\\00", section "__TEXT,__objc_methname,'

    for setter, replacement in [("setPixelFormat:", "aetherSetRenderPixelFormat:"),
                                ("setSampleCount:", "aetherSetRenderSampleCount:")]:
        if source.count(literal(setter)) != 1:
            raise ValueError(f"Missing Metal render-surface setter {setter}")
        source = source.replace(literal(setter), literal(replacement))
    return source


def adapt_texture_upload(source):
    # Unity's upload loop converts each mip and slice from its serialized
    # format to the upload format returned through the third argument.
    # LLVM 21 prints captures(none) where older Clang printed nocapture. Match
    # the SDK symbol, parameter types and SSA values, independent of attributes.
    value = r"(%[-\w.$]+)"
    function = re.search(
        r"^define [^\n]*?\bi64 @_ZN5metal11PixelFormatE13TextureFormatbPS0_\("
        r"i32 [^,\n]*?%[-\w.$]+, i1 [^,\n]*?" + value + r", ptr [^,\n]*?" + value +
        r"\)[^\n]*\{\n.*?^}", source, re.MULTILINE | re.DOTALL)
    if not function:
        raise ValueError("Missing Unity Metal texture upload format resolver")
    srgb, output = function.groups()

    def resolve(match):
        return (f"  %aetherUpload = call i64 @AetherUnityMetalUploadFormat(i64 {match[1]}, "
                f"i1 zeroext {srgb}, ptr {output})\n  ret i64 %aetherUpload")

    body, count = re.subn(r"^  ret i64 " + value, resolve, function.group(), flags=re.MULTILINE)
    if count != 1:
        raise ValueError("Unexpected Unity Metal texture upload return")
    return source[:function.start()] + body + source[function.end():] + "\ndeclare i64 @AetherUnityMetalUploadFormat(i64, i1 zeroext, ptr)\n"


def adapt_texture_decompression(source):
    # Unity's iOS SDK omits DXT1/DXT5/BC4/BC5/BC6H/BC7 decoders from
    # DecompressNativeTextureFormat, causing desktop compressed textures to
    # upload as zeroed black pixels. Fall back to our BC decoder when Unity
    # returns false for an unsupported compressed format.
    value = r"(%[-\w.$]+)"
    function = re.search(
        r"^define [^\n]*?\bi1 @_Z29DecompressNativeTextureFormat13TextureFormatS_iiPKjiiPj\("
        r"i32 [^,\n]*?" + value + r", i32 [^,\n]*?" + value +
        r", i32 [^,\n]*?" + value + r", i32 [^,\n]*?" + value +
        r", ptr [^,\n]*?" + value + r", i32 [^,\n]*?" + value +
        r", i32 [^,\n]*?" + value + r", ptr [^,\n]*?" + value +
        r"\)[^\n]*\{\n.*?^}", source, re.MULTILINE | re.DOTALL)
    if not function:
        raise ValueError("Missing Unity native texture decompression entry point")
    p0, p1, p2, p3, p4, p5, p6, p7 = function.groups()

    def fallback(match):
        return (
            f"  br i1 {match[1]}, label %aetherDecompDone, label %aetherDecompBC\n"
            f"aetherDecompBC:\n"
            f"  %aetherDecompRes = tail call zeroext i1 @AetherUnityDecompressBCTexture("
            f"i32 {p0}, i32 {p1}, i32 {p2}, i32 {p3}, ptr {p4}, i32 {p5}, i32 {p6}, ptr {p7})\n"
            f"  ret i1 %aetherDecompRes\n"
            f"aetherDecompDone:\n"
            f"  ret i1 true"
        )

    body, count = re.subn(r"^  ret i1 " + value + r"(?:, !dbg !\d+)?$", fallback, function.group(), flags=re.MULTILINE)
    if count != 1:
        raise ValueError(f"Unexpected Unity texture decompression return count ({count})")
    return (source[:function.start()] + body + source[function.end():] +
            "\ndeclare zeroext i1 @AetherUnityDecompressBCTexture(i32, i32, i32, i32, ptr, i32, i32, ptr)\n")


def find_sdk_member(archive, symbol):
    output = subprocess.check_output(["xcrun", "nm", "-g", archive], stderr=subprocess.DEVNULL, text=True)
    current = None
    for line in output.splitlines():
        if line.endswith(":"):
            current = line[:-1]
            if "(" in current and current.endswith(")"):
                current = current[current.rfind("(") + 1:-1]
        elif f" T _{symbol}" in line and current:
            return current
    raise ValueError(f"Missing SDK archive member defining {symbol}")


def adapt_scene_references(source):
    # Unity reuses a constructor's field value before deserializing an inline
    # object. Its IL2CPP serializer assumes that value has the declared type.
    # Delegate that check to the VM before following the field into a Mono object.
    function = re.search(r"^define [^\n]* @_Z30GetOrCreateObjectStoredInField[^\n]*\n.*?^}",
                         source, re.MULTILINE | re.DOTALL)
    if not function:
        raise ValueError("Missing Unity scene object field reader")
    read = (r"^  (%\d+) = ((?:tail )?call i64 @_ZNK17GeneralMonoObject17GetValueFromField"
            r"I18ScriptingObjectPtrEET_17ScriptingFieldPtr\([^\n]*?i64 (%\d+)\)[^\n]*)$")
    def check(match):
        result, call, field = match.groups()
        return (f"  %aetherFieldValue = {call}\n"
                f"  {result} = call i64 @AetherUnityCheckedSceneReference(i64 {field}, i64 %aetherFieldValue)")
    body, count = re.subn(read, check, function.group(), flags=re.MULTILINE)
    if count != 1:
        raise ValueError("Unexpected Unity scene object field reader")
    return (source[:function.start()] + body + source[function.end():] +
            "\ndeclare i64 @AetherUnityCheckedSceneReference(i64, i64)\n")


def compile_sdk_member(archive, member, build, clang, target, adapt):
    # Use the official SDK's embedded LLVM input for the adapted members.
    # All other renderer and serializer objects still come from its native archive.
    original = build / ("original-" + member)
    original.write_bytes(subprocess.check_output(["xcrun", "ar", "-p", archive, member]))
    output = build / member
    bitcode = output.with_suffix(".bc")
    ir = output.with_suffix(".ll")
    command(["xcrun", "segedit", original, "-extract", "__LLVM", "__bitcode", bitcode])
    command([clang, *target, "-Wno-override-module", "-S", "-emit-llvm", "-x", "ir", bitcode, "-o", ir])
    ir.write_text(adapt(ir.read_text()))
    command([clang, *target, "-O2", "-c", "-x", "ir", ir, "-o", output])
    return output


def compile_player(version, sdk, build, managed):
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
    units = [u for u in units if u.name != "main.mm"] + [HOST, WEBVIEW]
    registration = build / "RegisterMonoModules.cpp"
    generate_registration(libraries / "libiPhone-lib-il2cpp.a", registration)
    units = [registration if u.name == registration.name else u for u in units]
    include = ["-I" + str(p) for p in (root, root / "Classes", root / "Classes/Unity", root / "Classes/UI", libraries, cpp)]
    flags = [*target, "-Wno-deprecated-declarations", "-Wno-incompatible-pointer-types",
             "-Wno-deprecated-non-prototype", "-Wno-unguarded-availability-new", "-fblocks", "-O1", *include]
    # A legacy standalone player normally resolves both game data and saves relative
    # to the main application. Change those lookups in the SDK build copy only.
    patches = {
        "UnityAppController.mm": [('#import "UnityAppController.h"', '#import "UnityAppController.h"\nextern "C" UIWindow *AetherUnityCreatePlayerWindow(void);'),
                                  ('[[UIWindow alloc] initWithFrame: [UIScreen mainScreen].bounds]', 'AetherUnityCreatePlayerWindow()'),
                                  ('[[[NSBundle mainBundle] bundlePath] UTF8String]', 'getenv("EMU_APPLE_DATA_ROOT")')],
        # Assigning the root controller installs its view under the scene window.
        "UnityAppController+ViewHandling.mm": [('[_window addSubview: _rootView];\n    _window.rootViewController = _rootController;\n    [_window bringSubviewToFront: _rootView];',
                                                '_rootController.modalPresentationStyle = UIModalPresentationFullScreen;\n    _window.rootViewController = _rootController;')],
        "UnityView.mm": [('[[NSBundle bundleWithPath: @"/System/Library/Frameworks/QuartzCore.framework"] classNamed: @"CAMetalLayer"]',
                          'NSClassFromString(@"CAMetalLayer")')],
        "UnityAppController+Rendering.mm": [('[NSBundle bundleWithPath: @"/System/Library/Frameworks/Metal.framework"]',
                                             '[NSBundle bundleForClass:NSClassFromString(@"MTLSamplerDescriptor")]'),
                                            ('[CADisplayLink displayLinkWithTarget: self selector: @selector(repaintDisplayLink)]',
                                             '[_window.screen displayLinkWithTarget:self selector:@selector(repaintDisplayLink)]'),
                                            ('[_displayLink addToRunLoop: [NSRunLoop currentRunLoop] forMode: NSRunLoopCommonModes]',
                                             '[_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes]')],
        "MetalHelper.mm": [('#if PLATFORM_OSX\n    MTLPixelFormat pixelFormat = MTLPixelFormatDepth32Float_Stencil8;',
                            '#if PLATFORM_OSX || TARGET_OS_IOS\n    MTLPixelFormat pixelFormat = MTLPixelFormatDepth32Float_Stencil8;'),
                           ('#if PLATFORM_OSX\n    surface->stencilRB = surface->depthRB;',
                            '#if PLATFORM_OSX || TARGET_OS_IOS\n    surface->stencilRB = surface->depthRB;'),
                           ('txDesc.textureType = MTLTextureType2DMultisample;',
                            'txDesc.storageMode = MTLStorageModePrivate;\n        txDesc.textureType = MTLTextureType2DMultisample;'),
                           ('depthTexDesc.usage =', 'depthTexDesc.storageMode = MTLStorageModePrivate;\n    depthTexDesc.usage ='),
                           ('stencilTexDesc.usage =', 'stencilTexDesc.storageMode = MTLStorageModePrivate;\n    stencilTexDesc.usage =')],
        "FullScreenVideoPlayer.mm": [('[[NSBundle bundleWithPath: @"/System/Library/Frameworks/AVKit.framework"] classNamed: @"AVPlayerViewController"]',
                                      '[AVPlayerViewController class]')],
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
            args.append("-fobjc-arc")
        args.extend(["-x", "objective-c", "-std=gnu11"] if source.suffix == ".m" else ["-std=gnu++14"])
        args.extend(["-include", root / "Classes/Prefix.pch",
                     "-DRUNTIME_IL2CPP=1", "-DAETHER_UNITY_FRAMEWORK=" + name, "-c", input_file, "-o", obj])
        command(args)
        return obj

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(6, os.cpu_count() or 1)) as pool:
        object_files = list(pool.map(compile_one, units))
    decomp_member = find_sdk_member(libraries / "libiPhone-lib-il2cpp.a",
                                    "_Z29DecompressNativeTextureFormat13TextureFormatS_iiPKjiiPj")
    for member, adapt in [("RenderSurfaceMetal.o", adapt_render_surface),
                          ("TextureFormatMetal.o", adapt_texture_upload),
                          (decomp_member, adapt_texture_decompression),
                          ("runtime_mono_serializationbackend_directmemoryaccess_0.o", adapt_scene_references)]:
        object_files.append(compile_sdk_member(libraries / "libiPhone-lib-il2cpp.a", member, build, clang, target, adapt))
    response = build / "objects.rsp"
    response.write_text("".join('"' + str(p).replace('\\', '\\\\').replace('"', '\\"') + '"\n' for p in object_files))
    framework = build / (name + ".framework")
    framework.mkdir(exist_ok=True)
    dylib = framework / name
    frameworks = sorted({"AVKit", "Metal", "WebKit", *re.findall(r"(\w+)\.framework in Frameworks", (root / "Unity-iPhone.xcodeproj/project.pbxproj").read_text())})
    # The SDK crash reporter reads the Mach header of the host executable.
    args = [clang, *target, "-dynamiclib", "-Wl,-dead_strip", "-Wl,-U,__mh_execute_header", "-Wl,-install_name,@rpath/" + framework.name + "/" + name,
            "@" + str(response), libraries / "libiPhone-lib-il2cpp.a", managed,
            managed.parent.parent / "AetherUnityCompatibility.framework/AetherUnityCompatibility", "-lz", "-liconv", "-lc++"]
    for f in frameworks:
        args.extend(["-framework", f])
    command([*args, "-o", dylib])
    command(["lipo", dylib, "-verify_arch", "arm64"])
    props = {"CFBundleIdentifier": "org.aetherkiri." + name.lower(), "CFBundleName": name, "CFBundleExecutable": name,
             "CFBundleShortVersionString":"1.0", "CFBundleVersion":"1", "CFBundlePackageType":"FMWK",
             "NSPrincipalClass":name, "CFBundleSupportedPlatforms":["iPhoneOS"], "MinimumOSVersion":"16.0"}
    (framework / "Info.plist").write_bytes(plistlib.dumps(props))
    privacy_manifest = {
        "NSPrivacyTracking": False,
        "NSPrivacyTrackingDomains": [],
        "NSPrivacyCollectedDataTypes": [],
        "NSPrivacyAccessedAPITypes": [
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategorySystemBootTime",
             "NSPrivacyAccessedAPITypeReasons": ["35F9.1"]},
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryDiskSpace",
             "NSPrivacyAccessedAPITypeReasons": ["E174.1"]},
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryUserDefaults",
             "NSPrivacyAccessedAPITypeReasons": ["CA92.1"]},
            {"NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryFileTimestamp",
             "NSPrivacyAccessedAPITypeReasons": ["0A2A.1", "C617.1"]},
        ],
    }
    (framework / "PrivacyInfo.xcprivacy").write_bytes(plistlib.dumps(privacy_manifest))
    return framework

def stage_players(sdks, cache, frameworks, resources):
    # The 2017 C interface is a subset of the 2018 C interface. Both native
    # players link to the same interpreter and platform class library.
    api = sdks["2018.2.19f1"] / "il2cpp/libil2cpp/include"
    builder = HOST.parents[2] / "packages/AetherUnity/runtime/legacy_ios/build_interpreter.py"
    subprocess.run([sys.executable, builder, "--cache", cache, "--api", api, "--profile", resources / "Data/EmuAOT",
                    "--frameworks", frameworks], check=True)
    managed = frameworks / "AetherUnityManaged.framework/AetherUnityManaged"
    interpreter_id = arm64_uuid(managed)
    recipe = HOST.read_bytes() + WEBVIEW.read_bytes() + BCDEC.read_bytes() + Path(__file__).read_bytes() + subprocess.check_output(["xcodebuild", "-version"])
    recipe += subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"])
    catalog = {}
    for version, sdk in sdks.items():
        name = "AetherUnity" + version.split(".")[0]
        sdk_checksum = RELEASES[version][3]
        fingerprint = hashlib.sha256(recipe + sdk_checksum.encode() + interpreter_id.encode()).hexdigest()[:16]
        directory = cache / "ios-players" / fingerprint / version
        directory.mkdir(parents=True, exist_ok=True)
        binary = directory / (name + ".framework")
        if not binary.is_dir():
            with tempfile.TemporaryDirectory(dir=directory) as tmp:
                result = compile_player(version, sdk, Path(tmp), managed)
                result.rename(binary)
        command(["lipo", binary / name, "-verify_arch", "arm64"])
        shutil.copytree(binary, frameworks / binary.name)
        defaults = sdk / "Trampoline/Data/unity default resources"
        destination = resources / "legacy" / version
        destination.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(defaults, destination / defaults.name)
        modules = destination / "Managed"
        modules.mkdir()
        for assembly in (sdk / "Managed").glob("UnityEngine*.dll"):
            if re.fullmatch(r"UnityEngine(?:\.[A-Za-z0-9_]+)*\.dll", assembly.name):
                shutil.copyfile(assembly, modules / assembly.name)
        catalog[version] = {"framework": name, "architecture": "arm64", "backend": "mono-interpreter",
                            "sdk": sdk_checksum, "interpreter": interpreter_id, "defaults": sha256(defaults)}
    (resources / "legacy-players.plist").write_bytes(plistlib.dumps(catalog))
