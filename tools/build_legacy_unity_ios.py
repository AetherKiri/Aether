"""Link a versioned arm64 Unity framework from the official iOS Build Support SDK."""
import concurrent.futures
import unity_mobile_il2cpp as mobile
import hashlib
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import tempfile

from unity_legacy_sdk import IOS_RELEASES, arm64_uuid, checksum_id, ios_framework_name, ios_sdk, sha256
from stage_ios_game_import import app_target, read_project

HOST = Path(__file__).resolve().parents[1] / "bridge/unity_runtime/legacy_ios_host.mm"
WEBVIEW = HOST.with_name("legacy_ios_webview.mm")
BCDEC = Path(__file__).resolve().parents[1] / "packages/AetherUnity/_poc/native/emuimport/bcdec.h"


def command(args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        raise RuntimeError(result.stdout[-4500:])


def generate_registration(archive, destination, modern=False):
    # The SDK template contains empty test registrations. Unity's build pipeline
    # normally generates these entry points after stripping a game's assemblies.
    # An imported game can reference any binding in this version of the player.
    symbols = subprocess.check_output(["xcrun", "nm", "-gjU", archive], stderr=subprocess.DEVNULL, text=True)
    modules = set()
    c_modules = False
    bindings = set()
    for line in symbols.splitlines():
        if line.startswith("_RegisterModule_"):
            modules.add(line[1:])
            c_modules = True
            continue
        match = re.fullmatch(r"__Z(\d+)(Register(?:Module_|_)[A-Za-z_0-9]+)v", line)
        if match and len(match[2]) == int(match[1]):
            if match[2].startswith("RegisterModule_"):
                modules.add(match[2])
            else:
                bindings.add(match[2])
    modules = sorted(modules)
    bindings = sorted(bindings)
    if "RegisterModule_Core" not in modules or not any(n.startswith("Register_UnityEngine_Transform_") for n in bindings):
        raise ValueError(f"Missing Unity module or scripting registrations in {archive}")
    modules.remove("RegisterModule_Core")
    modules.insert(0, "RegisterModule_Core")
    with destination.open("w") as output:
        if modern:
            output.write('bool il2cpp_no_exceptions = false;\n')
            output.write('extern "C" bool Unity_il2cppNoExceptions() { return il2cpp_no_exceptions; }\n')
        if c_modules:
            for name in modules:
                output.write(f'extern "C" void {name}();\n')
            for name in [*bindings, "RegisterAllClassesGranular", "RegisterStaticallyLinkedModuleClasses"]:
                output.write(f"extern void {name}();\n")
            output.write('extern "C" void RegisterStaticallyLinkedModulesGranular() {\n')
            for target in modules:
                output.write(f"    {target}();\n")
            output.write("}\n")
            groups = {
                "RegisterAllClasses": ["RegisterAllClassesGranular"],
                "InvokeRegisterStaticallyLinkedModuleClasses": ["RegisterStaticallyLinkedModuleClasses"],
                "RegisterAllStrippedInternalCalls": bindings,
            }
            if not modern:
                groups["RegisterMonoModules"] = []
        else:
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


def adapt_texture_decompression(source, symbol="_Z29DecompressNativeTextureFormat13TextureFormatS_iiPKjiiPj",
                                helper="AetherUnityDecompressBCTexture"):
    # Unity's iOS SDK omits DXT1/DXT5/BC4/BC5/BC6H/BC7 decoders from
    # DecompressNativeTexture[Format], causing desktop compressed textures to
    # upload as zeroed black pixels. Fall back to our BC decoder when Unity
    # returns false for an unsupported compressed format.
    value = r"(%[-\w.$]+)"
    function = re.search(
        r"^define [^\n]*?\bi1 @" + re.escape(symbol) + r"\("
        r"i32 [^,\n]*?" + value + r", i32 [^,\n]*?" + value +
        r", i32 [^,\n]*?" + value + r", i32 [^,\n]*?" + value +
        r", ptr [^,\n]*?" + value + r", i32 [^,\n]*?" + value +
        r", i32 [^,\n]*?" + value + r", ptr [^,\n]*?" + value +
        r"\)[^\n]*\{\n.*?^}", source, re.MULTILINE | re.DOTALL)
    if not function:
        raise ValueError(f"Missing Unity native texture decompression entry point {symbol}")
    p0, p1, p2, p3, p4, p5, p6, p7 = function.groups()

    def fallback(match):
        return (
            f"  br i1 {match[1]}, label %aetherDecompDone, label %aetherDecompBC\n"
            f"aetherDecompBC:\n"
            f"  %aetherDecompRes = tail call zeroext i1 @{helper}("
            f"i32 {p0}, i32 {p1}, i32 {p2}, i32 {p3}, ptr {p4}, i32 {p5}, i32 {p6}, ptr {p7})\n"
            f"  ret i1 %aetherDecompRes\n"
            f"aetherDecompDone:\n"
            f"  ret i1 true"
        )

    body, count = re.subn(r"^  ret i1 " + value + r"(?:, !dbg !\d+)?$", fallback, function.group(), flags=re.MULTILINE)
    if count != 1:
        raise ValueError(f"Unexpected Unity texture decompression return count ({count}) for {symbol}")
    return (source[:function.start()] + body + source[function.end():] +
            f"\ndeclare zeroext i1 @{helper}(i32, i32, i32, i32, ptr, i32, i32, ptr)\n")


def find_sdk_member(archive, *symbols):
    output = subprocess.check_output(["xcrun", "nm", "-g", archive], stderr=subprocess.DEVNULL, text=True)
    targets = {f" T _{sym}": sym for sym in symbols}
    current = None
    for line in output.splitlines():
        if line.endswith(":"):
            current = line[:-1]
            if "(" in current and current.endswith(")"):
                current = current[current.rfind("(") + 1:-1]
        elif current:
            for needle, sym in targets.items():
                if needle in line:
                    return current, sym
    raise ValueError(f"Missing SDK archive member defining {' or '.join(symbols)}")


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


def sdk_member_has_bitcode(archive, member, build):
    probe = build / ("probe-" + member)
    probe.write_bytes(subprocess.check_output(["xcrun", "ar", "-p", archive, member]))
    load_cmds = subprocess.check_output(["otool", "-l", probe], text=True)
    probe.unlink(missing_ok=True)
    return "__LLVM" in load_cmds


def rename_sdk_member_symbol(archive, member, build, old_symbol, new_symbol):
    # Unity 2022.3+ iOS SDKs omit LLVM bitcode. Rename the Mach-O symbol table
    # string in-place (equal length) so our C++ wrapper in legacy_ios_host.mm
    # intercepts DecompressNativeTexture and delegates to the original routine.
    old_bytes = old_symbol.encode("ascii") + b"\x00"
    new_bytes = new_symbol.encode("ascii") + b"\x00"
    if len(old_bytes) != len(new_bytes):
        raise ValueError(f"Replacement symbol length mismatch: {old_symbol} vs {new_symbol}")
    data = bytearray(subprocess.check_output(["xcrun", "ar", "-p", archive, member]))
    magic, _, _, _, ncmds, _, _, _ = struct.unpack_from("<IIIIIIII", data, 0)
    if magic != 0xFEEDFACF:
        raise ValueError(f"Expected 64-bit Mach-O object for {member}")
    offset = 32
    stroff = strsize = 0
    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmd == 0x2:  # LC_SYMTAB
            _, _, stroff, strsize = struct.unpack_from("<IIII", data, offset + 8)
            break
        offset += cmdsize
    if not strsize:
        raise ValueError(f"Missing LC_SYMTAB in {member}")
    strtab = bytes(data[stroff:stroff + strsize])
    needle = b"\x00" + old_bytes
    if strtab.count(needle) != 1:
        raise ValueError(f"Expected unique symbol {old_symbol} in {member} string table")
    pos = stroff + strtab.index(needle) + 1
    data[pos:pos + len(new_bytes)] = new_bytes
    output = build / member
    output.write_bytes(data)
    return output


def embedded_splash_patches(source):
    # Some trampolines require the standalone app's launch storyboard. Aether
    # uses UILaunchScreen and is already running. Keep Unity's own temporary
    # controller for orientation and safe-area reporting, without loading a nib.
    guard = re.search(r'assert\(launchScreen != nil && @?"UILaunchStoryboardName key is missing from info\.plist"\);', source)
    if not guard:
        return []
    return [
        (guard.group(), '// An embedded host may have no launch storyboard.'),
        ('const bool hasXIB =', 'if (!launchScreen.length) {\n'
         '        self.backgroundColor = UIColor.blackColor;\n'
         '        return;\n'
         '    }\n'
         '    const bool hasXIB ='),
        ('window.rootViewController = self;\n    self.view = _splash;\n\n'
         '    [window addSubview: _splash];\n    [window bringSubviewToFront: _splash];',
         'self.view = _splash;\n    window.rootViewController = self;'),
    ]


def initial_focus_patch(source):
    # The embedded app is already active when Unity schedules startUnity:.
    # The 2020-22 players initialize their focus flag to true. The normal
    # setter skips the notification in that case, leaving newly loaded
    # behaviours waiting for a foreground transition. Force just this first
    # notification, after scene load, without resigning or pausing the app.
    startup = re.search(r"^-\s*\(void\)\s*startUnity(?=:|\s).*?^}", source, re.MULTILINE | re.DOTALL)
    if not startup:
        raise ValueError("Missing UnityAppController startUnity: implementation")
    body = startup.group()
    focus = list(re.finditer(r"(?m)^[ \t]*UnitySetPlayerFocus\s*\(\s*(?:1|true|YES)\s*\)\s*;", body))
    if len(focus) != 1 or "UnityLoadApplication(" not in body[:focus[0].start()]:
        raise ValueError("Unexpected Unity startup focus sequence")
    return body, body.replace(focus[0].group().strip(), "SetPlayerFocus(true, true);")


def compile_player(version, sdk, build, managed, dispatcher=None):
    name = ios_framework_name(version)
    clang = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--find", "clang++"], text=True).strip()
    sysroot = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
    target = ["-target", "arm64-apple-ios16.0", "-isysroot", sysroot]
    root = sdk / "Trampoline"
    modern = (root / "UnityFramework").is_dir()
    cpp = sdk / "il2cpp/libil2cpp/include"
    if not cpp.is_dir():
        cpp = sdk / "il2cpp/libil2cpp"
    libraries = root / "Libraries"
    build.mkdir(parents=True, exist_ok=True)
    info = read_project(root / "Unity-iPhone.xcodeproj")
    objects = info["objects"]
    if modern:
        root_obj = objects[info["rootObject"]]
        framework_targets = [objects[t] for t in root_obj["targets"] if objects[t].get("name") == "UnityFramework"]
        if not framework_targets:
            raise ValueError(f"Missing UnityFramework target in {version} Trampoline project")
        app = framework_targets[0]
    else:
        _, app = app_target(info)
    sources = next(objects[p]["files"] for p in app["buildPhases"] if objects[p]["isa"] == "PBXSourcesBuildPhase")
    paths = {f.name: f for f in root.rglob("*") if f.is_file()}
    units = [paths[Path(objects[objects[i]["fileRef"]]["path"]).name] for i in sources]
    if not units and version.startswith("6000."):
        # Unity 6 ships an empty PBXSourcesBuildPhase. The editor populates
        # it from the platform-specific trampoline during an ordinary export.
        units = [p for p in sorted((root / "Classes").rglob("*"))
                 if p.suffix in (".m", ".mm", ".cpp") and not p.stem.endswith(("+visionOS", "+tvOS"))]
        units += sorted(libraries.glob("*.cpp"))
    if paths.get("UnityAppController.mm") not in units:
        raise ValueError(f"No iOS entry point for Unity {version}")
    # We link the static engine archive. DynamicLibEngineAPI is only for
    # Unity's separate dynamic player and imports an unrelated callback table.
    units = [u for u in units if u.name not in ("main.mm", "DynamicLibEngineAPI.mm")]
    units += [HOST] if modern else [HOST, WEBVIEW]
    registration = build / ("Il2CppOptions.cpp" if modern else "RegisterMonoModules.cpp")
    generate_registration(libraries / "libiPhone-lib-il2cpp.a", registration, modern=modern)
    # 2019 already has UnityFramework but still names this generated unit
    # RegisterMonoModules.cpp. Replace the placeholder exactly once.
    if modern:
        units = [u for u in units if u.name != "RegisterMonoModules.cpp"]
    if any(u.name == registration.name for u in units):
        units = [registration if u.name == registration.name else u for u in units]
    else:
        units.append(registration)
    include_dirs = [build, root, root / "Classes", *(d for d in sorted((root / "Classes").rglob("*")) if d.is_dir()), libraries, cpp]
    if modern:
        include_dirs.append(root / "UnityFramework")
        (build / "pch-cpp.hpp").write_text("")
        (build / "pch-c.h").write_text("")
    include = ["-I" + str(p) for p in include_dirs]
    flags = [*target, "-Wno-deprecated-declarations", "-Wno-incompatible-pointer-types",
             "-Wno-deprecated-non-prototype", "-Wno-unguarded-availability-new", "-fblocks", "-O1", *include]
    if modern:
        ver_major, ver_minor, ver_patch = version.split("f", 1)[0].split(".")
        if ver_major == "6000":
            pp = paths["Preprocessor.h"]
            text = pp.read_text(encoding="utf-8-sig")
            if re.search(r"(?m)^#define PLATFORM_IOS\s+0\s*$", text):
                pp.write_text(re.sub(r"(?m)^(#define PLATFORM_IOS\s+)0\b", r"\g<1>1", text))
            if "initUnityWithScene:" in paths["UnityAppController.h"].read_text():
                flags.append("-DAETHER_UNITY_SCENE_START=1")
            if "engineLoadState" in paths["UnityAppController.h"].read_text():
                flags.append("-DAETHER_UNITY_ENGINE_LOAD_STATE=1")
            # Xcode normally copies public trampoline headers to this namespace.
            headers = build / "UnityFramework"
            headers.mkdir(exist_ok=True)
            for filename in ("LifeCycleListener.h", "RenderPluginDelegate.h"):
                if filename in paths:
                    shutil.copyfile(paths[filename], headers / filename)
        flags.extend([
            f"-DUNITY_VERSION_VER={ver_major}",
            f"-DUNITY_VERSION_MAJ={ver_minor}",
            f"-DUNITY_VERSION_MIN={ver_patch}",
        ])
    host_defines = ["-DAETHER_UNITY_MODERN_TRAMPOLINE=1"] if modern else []
    decomp_member = decomp_sym = None
    wrap_decompress_native = False
    if modern:
        decomp_member, decomp_sym = find_sdk_member(
            libraries / "libiPhone-lib-il2cpp.a",
            "_Z23DecompressNativeTexture14GraphicsFormatS_iiPKjiiPj",
            "_Z29DecompressNativeTextureFormat14GraphicsFormatS_iiPKjiiPj",
        )
        if not sdk_member_has_bitcode(libraries / "libiPhone-lib-il2cpp.a", decomp_member, build):
            if decomp_sym != "_Z23DecompressNativeTexture14GraphicsFormatS_iiPKjiiPj":
                raise ValueError(f"Unsupported non-bitcode decompression symbol: {decomp_sym}")
            wrap_decompress_native = True
            host_defines.append("-DAETHER_UNITY_WRAP_DECOMPRESS_GRAPHICS=1")
    # A legacy standalone player normally resolves both game data and saves relative
    # to the main application. Change those lookups in the SDK build copy only.
    if modern:
        controller = (root / "Classes/UnityAppController.mm").read_text(encoding="utf-8-sig")
        view_handling = (root / "Classes/UI/UnityAppController+ViewHandling.mm").read_text(encoding="utf-8-sig")
        vh_with_subview = '[_window addSubview: _rootView];\n    _window.rootViewController = _rootController;\n    [_window bringSubviewToFront: _rootView];'
        old_vh = (vh_with_subview if vh_with_subview in view_handling
                  else '_window.rootViewController = _rootController;\n    [_window bringSubviewToFront: _rootView];')
        patches = {
            "UnityAppController.mm": [
                ('#import "UnityAppController.h"', '#import "UnityAppController.h"\n'
                 'extern "C" UIWindow *AetherUnityCreatePlayerWindow(void);\n'
                 'extern void SetPlayerFocus(bool focused, bool forceNotify);'),
                initial_focus_patch(controller),
                ('[[UIWindow alloc] initWithFrame: [UIScreen mainScreen].bounds]', 'AetherUnityCreatePlayerWindow()'),
            ],
            "UnityAppController+ViewHandling.mm": [
                (old_vh, '_rootController.modalPresentationStyle = UIModalPresentationFullScreen;\n    _window.rootViewController = _rootController;'),
            ],
            "UnityAppController+Rendering.mm": [
                ('[NSBundle bundleWithPath: @"/System/Library/Frameworks/Metal.framework"]',
                 '[NSBundle bundleForClass:NSClassFromString(@"MTLSamplerDescriptor")]'),
                ('[CADisplayLink displayLinkWithTarget: self selector: @selector(repaintDisplayLink)]',
                 '[_window.screen displayLinkWithTarget:self selector:@selector(repaintDisplayLink)]'),
                ('[_displayLink addToRunLoop: [NSRunLoop currentRunLoop] forMode: NSRunLoopCommonModes]',
                 '[_displayLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes]'),
            ],
            "Filesystem.mm": [
                ('[[NSBundle mainBundle] bundlePath]', '[NSString stringWithUTF8String:getenv("EMU_APPLE_DATA_ROOT")]'),
                ('RETURN_SPECIAL_DIR(NSDocumentDirectory);', 'return getenv("EMU_APPLE_SAVE_ROOT");'),
            ],
        }
        if "initWithWindowScene: [self pickStartupWindowScene:" in controller:
            patches["UnityAppController.mm"][-1] = (
                "[[UIWindow alloc] initWithWindowScene: [self pickStartupWindowScene: application.connectedScenes]]",
                "AetherUnityCreatePlayerWindow()")
        elif "initWithWindowScene: scene" in controller:
            window = re.search(r"if \(scene == nil\)\s*_window = \[\[UIWindow alloc\] init\];\s*else\s*"
                               r"_window = \[\[UIWindow alloc\] initWithWindowScene: scene\];", controller)
            if not window:
                raise ValueError(f"Unexpected Unity window initializer in {version}")
            patches["UnityAppController.mm"][-1] = (window.group(), "_window = AetherUnityCreatePlayerWindow();")
        splash = root / "Classes/UI/SplashScreen.mm"
        if splash.is_file():
            splash_patches = embedded_splash_patches(splash.read_text(encoding="utf-8-sig"))
            if splash_patches:
                patches[splash.name] = splash_patches
    else:
        metal_helper = (root / "Classes/Unity/MetalHelper.mm").read_text(encoding="utf-8-sig")
        metal_guard = "#if PLATFORM_OSX || PLATFORM_TVOS" if "#if PLATFORM_OSX || PLATFORM_TVOS\n    MTLPixelFormat pixelFormat = MTLPixelFormatDepth32Float_Stencil8;" in metal_helper else "#if PLATFORM_OSX"
        video_player = (root / "Classes/Unity/FullScreenVideoPlayer.mm").read_text(encoding="utf-8-sig")
        avkit_lookup = '[[NSBundle bundleWithPath: @"/System/Library/Frameworks/AVKit.framework"] classNamed: @"AVPlayerViewController"]'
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
            "MetalHelper.mm": [(f'{metal_guard}\n    MTLPixelFormat pixelFormat = MTLPixelFormatDepth32Float_Stencil8;',
                                f'{metal_guard} || TARGET_OS_IOS\n    MTLPixelFormat pixelFormat = MTLPixelFormatDepth32Float_Stencil8;'),
                               (f'{metal_guard}\n    surface->stencilRB = surface->depthRB;',
                                f'{metal_guard} || TARGET_OS_IOS\n    surface->stencilRB = surface->depthRB;'),
                               ('txDesc.textureType = MTLTextureType2DMultisample;',
                                'txDesc.storageMode = MTLStorageModePrivate;\n        txDesc.textureType = MTLTextureType2DMultisample;'),
                               ('depthTexDesc.usage =', 'depthTexDesc.storageMode = MTLStorageModePrivate;\n    depthTexDesc.usage ='),
                               ('stencilTexDesc.usage =', 'stencilTexDesc.storageMode = MTLStorageModePrivate;\n    stencilTexDesc.usage =')],
            "Filesystem.mm": [('[NSBundle mainBundle].bundlePath', '[NSString stringWithUTF8String:getenv("EMU_APPLE_DATA_ROOT")]'),
                              ('RETURN_SPECIAL_DIR(NSDocumentDirectory);','return getenv("EMU_APPLE_SAVE_ROOT");')]
        }
        if avkit_lookup in video_player:
            patches["FullScreenVideoPlayer.mm"] = [(avkit_lookup, '[AVPlayerViewController class]')]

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
                     "-DRUNTIME_IL2CPP=1", "-DAETHER_UNITY_FRAMEWORK=" + name])
        if source == HOST:
            args.extend(host_defines)
        args.extend(["-c", input_file, "-o", obj])
        command(args)
        return obj

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(6, os.cpu_count() or 1)) as pool:
        object_files = list(pool.map(compile_one, units))
    if modern:
        if wrap_decompress_native:
            object_files.append(rename_sdk_member_symbol(
                libraries / "libiPhone-lib-il2cpp.a", decomp_member, build,
                "_" + decomp_sym, "__Z23AetherOrigNativeTexture14GraphicsFormatS_iiPKjiiPj",
            ))
        else:
            object_files.append(compile_sdk_member(
                libraries / "libiPhone-lib-il2cpp.a", decomp_member, build, clang, target,
                lambda ir: adapt_texture_decompression(ir, decomp_sym, "AetherUnityDecompressBCGraphicsTexture"),
            ))
    else:
        decomp_member, decomp_sym = find_sdk_member(
            libraries / "libiPhone-lib-il2cpp.a",
            "_Z29DecompressNativeTextureFormat13TextureFormatS_iiPKjiiPj",
        )
        scene_member, _ = find_sdk_member(
            libraries / "libiPhone-lib-il2cpp.a",
            "_Z30GetOrCreateObjectStoredInField17ScriptingFieldPtrR17GeneralMonoObjectb",
        )
        for member, adapt in [("RenderSurfaceMetal.o", adapt_render_surface),
                              ("TextureFormatMetal.o", adapt_texture_upload),
                              (decomp_member, lambda ir: adapt_texture_decompression(ir, decomp_sym)),
                              (scene_member, adapt_scene_references)]:
            object_files.append(compile_sdk_member(libraries / "libiPhone-lib-il2cpp.a", member, build, clang, target, adapt))
    response = build / "objects.rsp"
    response.write_text("".join('"' + str(p).replace('\\', '\\\\').replace('"', '\\"') + '"\n' for p in object_files))
    framework = build / (name + ".framework")
    framework.mkdir(exist_ok=True)
    dylib = framework / name
    frameworks = sorted({"AVKit", "AVFoundation", "CoreText", "CoreMedia", "CoreVideo", "CoreTelephony", "Metal", "WebKit",
                         "AudioToolbox", "GameController", "CoreMotion", "CoreGraphics", "CoreLocation", "QuartzCore",
                         "SystemConfiguration", "Security", "VideoToolbox", "UIKit", "Foundation",
                         *re.findall(r"(\w+)\.framework in Frameworks", (root / "Unity-iPhone.xcodeproj/project.pbxproj").read_text())})
    static_libs = [libraries / "libiPhone-lib-il2cpp.a"]
    if (libraries / "baselib.a").is_file():
        static_libs.append(libraries / "baselib.a")
    # The SDK crash reporter reads the Mach header of the host executable.
    args = [clang, *target, "-dynamiclib", "-Wl,-dead_strip", "-Wl,-U,__mh_execute_header", "-Wl,-install_name,@rpath/" + framework.name + "/" + name,
            "@" + str(response), *static_libs, *([dispatcher] if dispatcher else []), managed,
            managed.parent.parent / "AetherUnityCompatibility.framework/AetherUnityCompatibility", "-lz", "-liconv", "-lc++"]
    for f in frameworks:
        args.extend(["-framework", f])
    command([*args, "-o", dylib])
    command(["lipo", dylib, "-verify_arch", "arm64"])
    if dispatcher:
        mobile.verify_ios_dispatch(dylib)
    props = {"CFBundleIdentifier": "org.aetherkiri." + name.lower().replace("_", "-"), "CFBundleName": name, "CFBundleExecutable": name,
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

def link_identity(binary):
    # A player only imports symbols from a framework. Rebuilding the VM
    # without changing those exports must not redownload every Unity SDK.
    names = subprocess.check_output(["xcrun", "nm", "-gjU", binary]).splitlines()
    return hashlib.sha256(b"\0".join([binary.name.encode(), *sorted(names)])).hexdigest()


def stage_players(cache, frameworks, resources):
    # The legacy Mono profiles share the 2022.3 scripting interface.
    api_version = "2022.3.26f1"
    api_stamp_id = checksum_id(IOS_RELEASES[api_version][1])
    api = cache / "legacy-mono-api"
    api_stamp = api / ".source-sha256"
    if not (api_stamp.is_file() and api_stamp.read_text().strip() == api_stamp_id and
            (api / "il2cpp-api.h").is_file() and (api / "il2cpp-api-functions.h").is_file()):
        sdk_for_api = ios_sdk(cache, api_version)
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            staged_api = Path(tmp) / "include"
            api_src = sdk_for_api / "il2cpp/libil2cpp/include"
            if api_src.is_dir():
                shutil.copytree(api_src, staged_api)
            else:
                staged_api.mkdir()
                libil2cpp = sdk_for_api / "il2cpp/libil2cpp"
                for header in (*libil2cpp.glob("il2cpp-api*.h"), *libil2cpp.glob("il2cpp-config*.h")):
                    shutil.copyfile(header, staged_api / header.name)
                os_c_api = libil2cpp / "os/c-api"
                if os_c_api.is_dir():
                    (staged_api / "os/c-api").mkdir(parents=True)
                    for header in os_c_api.glob("il2cpp-config*.h"):
                        shutil.copyfile(header, staged_api / "os/c-api" / header.name)
            (staged_api / api_stamp.name).write_text(api_stamp_id + "\n")
            if api.exists():
                shutil.rmtree(api)
            staged_api.rename(api)
    builder = HOST.parents[2] / "packages/AetherUnity/runtime/legacy_ios/build_interpreter.py"
    subprocess.run([sys.executable, builder, "--cache", cache, "--api", api, "--profile", resources / "Data/EmuAOT",
                    "--frameworks", frameworks], check=True)
    # Free the Mono bare git mirrors once AetherUnityManaged.framework is cached.
    shutil.rmtree(cache / "mono-source", ignore_errors=True)
    managed = frameworks / "AetherUnityManaged.framework/AetherUnityManaged"
    interpreter_id = arm64_uuid(managed)
    releases, aliases = mobile.players()
    vm = mobile.ios_vm(cache, frameworks, resources)
    dispatcher = mobile.ios_dispatch(frameworks, managed, vm)
    vm_id = arm64_uuid(vm)
    mono_link, vm_link, dispatch_link = map(link_identity, (managed, vm, dispatcher))
    importer_id = arm64_uuid(frameworks / "AetherUnityImport.framework/AetherUnityImport")
    recipe = HOST.read_bytes() + WEBVIEW.read_bytes() + BCDEC.read_bytes() + Path(__file__).read_bytes() + subprocess.check_output(["xcodebuild", "-version"])
    recipe += subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"])
    catalog = {}
    native = {}
    for version in dict.fromkeys([*IOS_RELEASES, *releases]):
        print("Staging Unity iOS", version, flush=True)
        name = ios_framework_name(version)
        mono = version in IOS_RELEASES
        shared = mono and version in releases
        release = IOS_RELEASES[version] if mono else (releases[version]["revision"], releases[version]["ios"])
        if shared and release[0] != releases[version]["revision"]:
            raise ValueError(f"Cannot share Unity player {version} with a different SDK revision")
        sdk_checksum = checksum_id(release[1])
        binding = dispatch_link + mono_link if shared else mono_link if mono else vm_link
        fingerprint = hashlib.sha256(recipe + sdk_checksum.encode() + binding.encode()).hexdigest()[:16]
        directory = cache / "ios-players" / fingerprint / version
        directory.mkdir(parents=True, exist_ok=True)
        binary = directory / (name + ".framework")
        cached_res = directory / "resources"
        defaults_cached = cached_res / "unity default resources"
        managed_cached = cached_res / "Managed"
        if not (binary.is_dir() and defaults_cached.is_file() and (managed_cached / "UnityEngine.CoreModule.dll").is_file()):
            sdk = ios_sdk(cache, version, release)
            try:
                if not binary.is_dir():
                    with tempfile.TemporaryDirectory(dir=directory) as tmp:
                        result = compile_player(version, sdk, Path(tmp), managed if mono else vm, dispatcher if shared else None)
                        result.rename(binary)
                if not (defaults_cached.is_file() and (managed_cached / "UnityEngine.CoreModule.dll").is_file()):
                    with tempfile.TemporaryDirectory(dir=directory) as tmp:
                        staged_res = Path(tmp) / "resources"
                        staged_res.mkdir()
                        shutil.copyfile(sdk / "Trampoline/Data/unity default resources", staged_res / "unity default resources")
                        modules = staged_res / "Managed"
                        modules.mkdir()
                        managed_src = sdk / "Variations/il2cpp/Managed"
                        if not managed_src.is_dir():
                            managed_src = sdk / "Managed"
                        for assembly in managed_src.glob("UnityEngine*.dll"):
                            if re.fullmatch(r"UnityEngine(?:\.[A-Za-z0-9_]+)*\.dll", assembly.name):
                                shutil.copyfile(assembly, modules / assembly.name)
                        if (sdk / "Trampoline/UnityFramework").is_dir():
                            (staged_res / ".modern").write_text("1\n")
                        if cached_res.exists():
                            shutil.rmtree(cached_res)
                        staged_res.rename(cached_res)
            finally:
                # Reclaim ~350 MiB per extracted SDK once its framework and runtime data are cached.
                shutil.rmtree(sdk, ignore_errors=True)
        command(["lipo", binary / name, "-verify_arch", "arm64"])
        shutil.copytree(binary, frameworks / binary.name)
        destination = resources / "legacy" / version
        destination.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(defaults_cached, destination / "unity default resources")
        if version in releases:
            native[version] = {"framework": name, "architecture": "arm64", "backend": "il2cpp",
                               "version": version, "sdk": sdk_checksum, "interpreter": vm_id,
                               "importer": importer_id, "defaults": sha256(defaults_cached), "shared": shared}
        if not mono:
            continue
        shutil.copytree(managed_cached, destination / "Managed")
        record = {"framework": name, "architecture": "arm64", "backend": "mono-interpreter",
                  "sdk": sdk_checksum, "interpreter": interpreter_id, "defaults": sha256(defaults_cached)}
        # 2017 now uses the shared BuildSettings converter for both revisions.
        if (cached_res / ".modern").is_file() or version != "2018.2.19f1":
            record["managed"] = version
        catalog[version] = record
    for alias, target in aliases.items():
        native[alias] = native[target]
    (resources / "il2cpp-players.plist").write_bytes(plistlib.dumps(native))
    shutil.rmtree(cache / "ios-sdk", ignore_errors=True)
    (resources / "legacy-players.plist").write_bytes(plistlib.dumps(catalog))
