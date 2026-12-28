"""Install and verify pinned Unity players for Apple platforms."""
import base64
import fnmatch
import hashlib
import json
import lzma
import os
from pathlib import Path
import plistlib
import re
import shutil
import struct
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from urllib.parse import unquote, urlsplit
import zipfile
import zlib

# Unity Editor release archive, macOS Mono playback support and iOS Build Support.
IOS_IPA = "EmuLibrary-ios-arm64-unsigned.ipa"

# The small Windows-hosted Mac target module contains the Intel macOS player.
RELEASES = {
    "2017.4.8f1": ("5ab7f4878ef1", "Mac", "d45ebb39a007b116ff64fac4ead6eea95c1dcff2ba151717a55cd3e8c9b4659e",
                   "d75f13736bf15db19d1f64ea4d4ddef552be6ef17c1cbf048fc6e975baece0d2"),
    "2018.2.19f1": ("06990f28ba00", "Mac-Mono", "7fa4fa57e97afb6189d55afe9322171a7dce891534786d828c24b1e2c1ad7719",
                    "a6b244bb6ef0a67f208323838a78f172294f346b32f5cc915198532e8d1ffd9e"),
}

# Official iOS Build Support SDKs linked against AetherUnityManaged.framework.
# 2020.3+ entries pin Unity's official global Release API SRI digests so builds
# never silently ingest regional China-edition (f1c*) binaries.
IOS_RELEASES = {
    "2017.4.8f1": ("5ab7f4878ef1", "d75f13736bf15db19d1f64ea4d4ddef552be6ef17c1cbf048fc6e975baece0d2"),
    "2018.2.19f1": ("06990f28ba00", "a6b244bb6ef0a67f208323838a78f172294f346b32f5cc915198532e8d1ffd9e"),
    "2018.3.10f1": ("f88de2c96e63", "md5-5OKRlnIe1rd8RtEzcG6P0Q=="),
    "2020.3.48f1": ("b805b124c6b7", "md5-N0wnH19LozWi4XTG8296QQ=="),
    "2021.3.45f1": ("0da89fac8e79", "md5-xfReds8k+ck6+P8/kWYtKg=="),
    "2022.3.26f1": ("ec6cd8118806", "md5-sMuv9+OpzU+5BB3kaDsg7A=="),
    "6000.0.31f1": ("a206c360e2a8", "md5-gfBQM46z6ohG2EoRaT4F7A=="),
    "6000.1.7f1": ("13a8ffad9172", "md5-3KbLEGV3YF/VNXTMKO1X5Q=="),
    "6000.3.12f1": ("fca03ac9b0d5", "md5-jsewIMLTDBGA+Ku8akwPAw=="),
}


def ios_framework_name(version):
    if version == "2017.4.8f1":
        return "AetherUnity2017"
    if version == "2018.2.19f1":
        return "AetherUnity2018"
    return "AetherUnity" + version.split("f", 1)[0].replace(".", "_")

# The 2018.3 Mac target includes its platform-managed engine assemblies beside
# the player. Keep the device SDK list independent of macOS playback support.
MAC_TARGETS = {v: (rev, module, digest, None) for v, (rev, module, digest, _) in RELEASES.items()}
MAC_TARGETS["2018.3.10f1"] = (
    "f88de2c96e63", "Mac-Mono", "a9d8f4a8c13e71d75031a5e846b6823b41d43025dd4ee13049a900d58bff0b31",
    "30fec8f0c515b7d3041dbb2a673cab06e28d1f1b0bdc5e1c23c01c7d8ce5f1fa",
)


def sha256(path):
    result = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(2 << 20), b""):
            result.update(block)
    return result.hexdigest()


def md5_sri(path):
    result = hashlib.md5()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(2 << 20), b""):
            result.update(block)
    return "md5-" + base64.b64encode(result.digest()).decode("ascii")


def checksum_id(checksum):
    return checksum[0] if isinstance(checksum, (tuple, list)) else checksum


def matches_checksum(path, checksum):
    expected = (checksum,) if isinstance(checksum, str) else tuple(checksum)
    sha = None
    md5 = None
    for item in expected:
        if item.startswith("md5-"):
            if md5 is None:
                md5 = md5_sri(path)
            if md5 == item:
                return True
        else:
            if sha is None:
                sha = sha256(path)
            if sha == item:
                return True
    return False


def verify_target_modules(directory, expected):
    manifest = "".join(path.name + ":" + sha256(path) for path in sorted(directory.iterdir()))
    if hashlib.sha256(manifest.encode()).hexdigest() != expected:
        raise ValueError(f"Unexpected Mac standalone engine modules in {directory}")


def fetch_official_installer(url, installer):
    # Ask curl for one hop at a time so we can reject a regional Location
    # before making a request to that host or downloading its installer.
    for _ in range(11):  # Initial request plus at most ten redirects.
        target = urlsplit(url)
        host = unquote(target.hostname or "").encode("idna").decode("ascii").lower().rstrip(".")
        if target.scheme != "https" or not host or target.username is not None:
            raise ValueError("Unity installer URL must use HTTPS with no credentials")
        if host == "unitychina.cn" or host.endswith(".unitychina.cn"):
            raise ValueError(f"Unity download redirected to the regional China mirror ({host})")
        response = subprocess.run(
            ["curl", "--disable", "--fail", "--retry", "3", "--retry-all-errors", "--proto", "=https",
             "--write-out", "%{http_code}\\n%{redirect_url}", "--output", installer, url],
            check=True, stdout=subprocess.PIPE, text=True,
        )
        status, _, redirect = response.stdout.partition("\n")
        if status in {"301", "302", "303", "307", "308"} and redirect:
            installer.unlink(missing_ok=True)
            url = redirect
        elif status == "200":
            return
        else:
            raise ValueError(f"Unexpected Unity installer response (HTTP {status})")
    raise ValueError("Too many redirects for the Unity installer")


def cached_download(cache, url, checksum, *, release_fallback=False):
    directory = cache / "downloads"
    directory.mkdir(parents=True, exist_ok=True)
    path = directory / url.rsplit("/", 1)[-1]
    if path.is_file() and matches_checksum(path, checksum):
        return path
    with tempfile.TemporaryDirectory(dir=directory) as work:
        tmp = Path(work) / path.name
        try:
            if release_fallback:
                fetch_official_installer(url, tmp)
            else:
                subprocess.run(
                    ["curl", "-fsSL", "--retry", "3", "--retry-all-errors", "--proto", "=https",
                     "--proto-redir", "=https", "-o", tmp, url],
                    check=True, capture_output=True, text=True,
                )
            if not matches_checksum(tmp, checksum):
                raise ValueError(
                    f"Runtime download checksum mismatch: {path.name} "
                    f"(source={url}, size={tmp.stat().st_size}, md5={md5_sri(tmp)}, sha256={sha256(tmp)})"
                )
        except (OSError, subprocess.CalledProcessError, ValueError) as official_error:
            if not release_fallback:
                raise
            # curl may have left a partial or incorrectly regionalized file.
            tmp.unlink(missing_ok=True)
            try:
                subprocess.run(
                    ["gh", "release", "download", "unity-sdk-cache", "--repo", "github.com/AetherKiri/AetherUnity",
                     "--pattern", path.name, "--output", tmp],
                    check=True, capture_output=True, text=True,
                )
            except (OSError, subprocess.CalledProcessError):
                raise RuntimeError(
                    f"Official Unity download failed and Release fallback could not fetch {path.name}. "
                    "Check that gh is installed and authenticated, you can read AetherKiri/AetherUnity, and the asset exists."
                ) from official_error
            if not tmp.is_file() or not matches_checksum(tmp, checksum):
                raise ValueError(f"Unity Release fallback checksum mismatch: {path.name}") from official_error
        os.replace(tmp, path)
    return path


def download(cache, revision, relative, checksum):
    return cached_download(cache, f"https://download.unity3d.com/download_unity/{revision}/{relative}",
                           checksum, release_fallback=True)


MONO_PACKAGE = "https://download.mono-project.com/archive/6.12.0/macos-10-universal/MonoFramework-MDK-6.12.0.206.macos10.xamarin.universal.pkg"
MONO_SHA256 = "80b0dbfa59ba9ed76dbf1393998e6a2ed2d1ccc8f5850c7a46fbe31a2aea88d8"


def drawing_libraries(cache):
    # Mono's System.Drawing uses GDI+ for operations such as JPEG save thumbnails.
    target = cache / ("drawing-x86_64-" + MONO_SHA256[:16])
    if (target / "Drawing/libgdiplus.0.dylib").is_file():
        return target
    package = cached_download(cache, MONO_PACKAGE, MONO_SHA256)
    prefix = "/Library/Frameworks/Mono.framework/Versions/6.12.0/lib/"
    with tempfile.TemporaryDirectory(dir=cache) as temp:
        work = Path(temp)
        subprocess.run(["xar", "-xf", package, "mono.pkg/Payload", "Resources/License.rtf"], cwd=work, check=True)
        subprocess.run(["tar", "-xf", "mono.pkg/Payload", "." + prefix + "*.dylib"], cwd=work, check=True)
        result = work / "result"
        output = result / "Drawing"
        output.mkdir(parents=True)
        shutil.copy2(work / "Resources/License.rtf", result / "Mono-Licenses.rtf")
        pending = ["libgdiplus.0.dylib"]
        while pending:
            name = pending.pop()
            dest = output / name
            if dest.exists():
                continue
            original = work / prefix.lstrip("/") / name
            subprocess.run(["lipo", original, "-thin", "x86_64", "-output", dest], check=True)
            dest.chmod(0o755)
            commands = ["install_name_tool", "-id", "@loader_path/" + name]
            dependencies = subprocess.check_output(["otool", "-L", dest], text=True).splitlines()[2:]
            for entry in dependencies:
                dep = entry.strip().partition(" (")[0]
                if dep.startswith(prefix):
                    relative = dep[len(prefix):]
                    if "/" in relative:
                        raise ValueError(f"Unexpected nested Mono dependency {dep}")
                    commands.extend(["-change", dep, "@loader_path/" + relative])
                    pending.append(relative)
                elif not dep.startswith(("/usr/lib/", "/System/Library/")):
                    raise ValueError(f"Unresolved Mono drawing dependency {dep}")
            subprocess.run([*commands, dest], check=True)
            subprocess.run(["codesign", "-fs", "-", dest], check=True)
        result.rename(target)
    return target


def drawing_fingerprint(player):
    directory = player / "Contents/Frameworks/Drawing"
    if not (directory / "libgdiplus.0.dylib").is_file():
        raise ValueError("Missing desktop System.Drawing library")
    files = [*sorted(directory.glob("*.dylib")), player / "Contents/Resources/fonts.conf"]
    return hashlib.sha256("".join(p.name + ":" + sha256(p) for p in files).encode()).hexdigest()


def build_mac_cubism(packages, build):
    core = packages / "AetherInternal/third_party/cubism/Core/lib/macos/x86_64/libLive2DCubismCore.a"
    library = build / "libLive2DCubismCore.dylib"
    if not core.is_file():
        library.unlink(missing_ok=True)
        return
    # Unity SDKs for pre-offscreen models use the original drawable-only export.
    subprocess.run(["xcrun", "--sdk", "macosx", "clang++", "-dynamiclib", "-arch", "x86_64",
                    "-mmacosx-version-min=10.15", "-Wl,-force_load," + str(core),
                    "-Wl,-alias,_csmGetRenderOrders,_csmGetDrawableRenderOrders",
                    "-install_name", "@rpath/" + library.name, "-o", library], check=True)


def apple_codec_options(triplet):
    # The Intel player and iOS framework build independently of the host app.
    root = Path(__file__).resolve().parents[1]
    vcpkg = root / ".devtools/vcpkg"
    if not (vcpkg / ".vcpkg-root").is_file() and os.environ.get("VCPKG_ROOT"):
        vcpkg = Path(os.environ["VCPKG_ROOT"]).resolve()
    return [
        f"-DCMAKE_TOOLCHAIN_FILE={vcpkg}/scripts/buildsystems/vcpkg.cmake",
        f"-DVCPKG_MANIFEST_DIR={root}/vcpkg/unity-apple",
        f"-DVCPKG_OVERLAY_TRIPLETS={root}/vcpkg/triplets",
        f"-DVCPKG_TARGET_TRIPLET={triplet}",
    ]


def mac_compatibility(cache, drawing):
    packages = Path(__file__).resolve().parents[1] / "packages"
    source = packages / "AetherUnity/runtime"
    build = cache / "runtime-apple" / "x64-osx-unity"
    subprocess.run(["cmake", "-S", source, "-B", build, "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
                    "-DAETHER_UNITY_COMPONENT=desktop-compat", *apple_codec_options("x64-osx-unity"),
                    f"-DAETHER_UNITY_GDIPLUS={drawing / 'Drawing/libgdiplus.0.dylib'}",
                    "-DCMAKE_OSX_ARCHITECTURES=x86_64", "-DCMAKE_OSX_DEPLOYMENT_TARGET=10.15"], check=True)
    subprocess.run(["cmake", "--build", build, "--target", "AetherUnityCompatibility", "AetherUnityDrawing",
                    "--parallel", "6"], check=True)
    build_mac_cubism(packages, build)
    return build


def install_mono_window_api(player, build, drawing):
    library = build / "libAetherUnityCompatibility.dylib"
    target = "@executable_path/../Frameworks/" + library.name
    shutil.copy2(library, player / "Contents/Frameworks" / library.name)
    cubism = build / "libLive2DCubismCore.dylib"
    if cubism.is_file():
        shutil.copy2(cubism, player / "Contents/Frameworks" / cubism.name)
    shutil.copytree(drawing / "Drawing", player / "Contents/Frameworks/Drawing")
    drawing_dir = player / "Contents/Frameworks/Drawing"
    shutil.copy2(build / "libAetherUnityDrawing.dylib", drawing_dir)
    config_source = Path(__file__).resolve().parents[1] / "packages/AetherUnity/runtime/apple/fonts.conf"
    shutil.copy2(config_source, player / "Contents/Resources/fonts.conf")
    shutil.copy2(drawing / "Mono-Licenses.rtf", player / "Contents/Resources/Mono-Licenses.rtf")
    apis = {
        "user32": ("GetActiveWindow", "GetForegroundWindow", "FindWindow", "FindWindowA", "FindWindowW",
                   "EnumThreadWindows", "GetClassName", "GetClassNameA", "GetClassNameW",
                   "SetWindowText", "SetWindowTextA", "SetWindowTextW", "IsIconic", "GetWindowRect",
                   "GetClientRect", "GetCursorPos", "SetCursorPos", "ClientToScreen", "SetWindowPos", "MoveWindow",
                   "ShowWindow", "GetTopWindow", "GetWindow", "GetWindowThreadProcessId", "GetWindowLong", "GetWindowLongPtr", "SetWindowLong", "SetWindowLongPtr",
                   "CallWindowProc", "DefWindowProc", "MessageBox", "MessageBoxA", "MessageBoxW"),
        "kernel32": ("GetCurrentThreadId", "GetUserDefaultUILanguage", "GetWindowsDirectory", "GetWindowsDirectoryA", "GetWindowsDirectoryW",
                     "GetVolumeInformation", "GetVolumeInformationA", "GetVolumeInformationW"),
    }
    for runtime in ("Mono", "MonoBleedingEdge"):
        config = player / "Contents" / runtime / "etc/mono/config"
        if not config.is_file():
            continue
        doc = ET.parse(config)
        for name in ("gilzoide-sqlite-net", "gilzoide-sqlite-net.dll"):
            ET.SubElement(doc.getroot(), "dllmap", dll="i:" + name, target="/usr/lib/libsqlite3.dylib")
        for name in ("gdiplus", "gdiplus.dll", "libgdiplus", "libgdiplus.dylib", "libgdiplus.so.0"):
            mapping = ET.SubElement(doc.getroot(), "dllmap", dll="i:" + name,
                                    target="@executable_path/../Frameworks/Drawing/libgdiplus.0.dylib")
            ET.SubElement(mapping, "dllentry", name="GdipCreateBitmapFromScan0", target="AetherCreateBitmapFromScan0",
                          dll="@executable_path/../Frameworks/Drawing/libAetherUnityDrawing.dylib")
        if cubism.is_file():
            for name in ("Live2DCubismCore", "Live2DCubismCore.dll"):
                ET.SubElement(doc.getroot(), "dllmap", dll="i:" + name,
                              target="@executable_path/../Frameworks/" + cubism.name)
        for module in ("libwebp", "libwebpdecoder", "libwebpdemux", "nekonyanproc"):
            for name in (module, module + ".dll"):
                ET.SubElement(doc.getroot(), "dllmap", dll="i:" + name, target=target)
        for module, functions in apis.items():
            for name in (module, module + ".dll"):
                mapping = ET.SubElement(doc.getroot(), "dllmap", dll="i:" + name)
                for symbol in functions:
                    ET.SubElement(mapping, "dllentry", dll=target, name=symbol, target=symbol)
        ET.indent(doc)
        doc.write(config, encoding="utf-8", xml_declaration=False)


def build_mac_presentation(cache):
    source = Path(__file__).resolve().parents[1] / "packages/AetherUnity/runtime/apple"
    out = cache / "mac-presentation"
    out.mkdir(parents=True, exist_ok=True)
    # The four standalone Mono SDKs are Intel-only. HybridCLR also ships as arm64.
    compiler = ["xcrun", "--sdk", "macosx", "clang++", "-std=c++17", "-O2", "-fobjc-arc",
                "-arch", "x86_64", "-arch", "arm64", "-mmacosx-version-min=10.15"]
    adapter = out / "libAetherUnityPresentation.dylib"
    subprocess.run([*compiler, "-dynamiclib", source / "embedded_player.mm", source / "mono_presentation.mm",
                    "-framework", "AppKit", "-framework", "Metal", "-framework", "MetalPerformanceShaders",
                    "-framework", "QuartzCore", "-framework", "CoreGraphics",
                    "-install_name", "@rpath/" + adapter.name, "-o", adapter], check=True)
    launcher = out / "AetherUnityLauncher"
    subprocess.run([*compiler, source / "mono_launcher.mm", "-framework", "Foundation", "-o", launcher], check=True)
    for binary in (adapter, launcher):
        subprocess.run(["codesign", "--force", "--sign", "-", binary], check=True)
    return out


def install_mac_presentation(player, presentation):
    contents = player / "Contents"
    info_path = contents / "Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    engine = info.get("AetherUnityEngineExecutable", info["CFBundleExecutable"])
    if Path(engine).name != engine or not (contents / "MacOS" / engine).is_file():
        raise ValueError("Missing Unity SDK executable")
    for folder, name in [("MacOS", "AetherUnityLauncher"), ("Frameworks", "libAetherUnityPresentation.dylib")]:
        shutil.copy2(presentation / name, contents / folder / name)
    info.update(CFBundleExecutable="AetherUnityLauncher", AetherUnityEngineExecutable=engine, LSBackgroundOnly=True)
    info_path.write_bytes(plistlib.dumps(info))
    # The SDK binary is now nested code. Its previous signature sealed it as
    # the bundle's main executable, including the original Info.plist.
    executable = contents / "MacOS" / engine
    executable.chmod(0o755)
    subprocess.run(["codesign", "--force", "--sign", "-", executable], check=True)


def verify_architectures(binary, *required):
    actual = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
    missing = set(required).difference(actual)
    if missing:
        raise ValueError(f"{binary} is missing architecture(s) {', '.join(sorted(missing))}")


def verify_mac_presentation(player):
    contents = player / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    engine = info.get("AetherUnityEngineExecutable", "")
    if (info.get("CFBundleExecutable") != "AetherUnityLauncher" or not info.get("LSBackgroundOnly")
            or not engine or Path(engine).name != engine or not (contents / "MacOS" / engine).is_file()):
        raise ValueError(f"Missing embedded Unity player entry in {player.name}")
    for path in (contents / "MacOS/AetherUnityLauncher", contents / "Frameworks/libAetherUnityPresentation.dylib"):
        verify_architectures(path, "x86_64", "arm64")
        subprocess.run(["codesign", "--verify", "--strict", path], check=True)


def mac_compatibility_fingerprint(player):
    contents = player / "Contents"
    files = (contents / "Frameworks/libAetherUnityCompatibility.dylib",
             contents / "Frameworks/libAetherUnityPresentation.dylib", contents / "MacOS/AetherUnityLauncher")
    cubism = contents / "Frameworks/libLive2DCubismCore.dylib"
    if cubism.is_file():
        files += (cubism,)
    files += tuple(config for name in ("Mono", "MonoBleedingEdge")
                   if (config := contents / name / "etc/mono/config").is_file())
    return hashlib.sha256("".join(sha256(path) for path in files).encode()).hexdigest()


def stage_mono_player(source, helpers, version, checksum, importer, build, drawing, presentation):
    install_mono_window_api(source, build, drawing)
    install_mac_presentation(source, presentation)
    exe = source / "Contents/MacOS/UnityPlayer"
    verify_architectures(exe, "x86_64")
    for lib in sorted(source.rglob("*.dylib")):
        lib.chmod(0o755)
        subprocess.run(["codesign", "-f", "-s", "-", lib], check=True)
    subprocess.run(["codesign", "-f", "-s", "-", source], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", source], check=True)
    dest = helpers / ("Unity" + version.replace(".", "_") + ".app")
    dest.parent.mkdir(parents=True, exist_ok=True)
    if dest.exists():
        shutil.rmtree(dest)
    shutil.move(source, dest)
    return {"sdk": checksum, "backend": "mono", "architecture": "x86_64", "player": dest.name,
                        "drawing": drawing_fingerprint(dest), "compat": mac_compatibility_fingerprint(dest), "importer": importer}


# Historical archives are still pinned in dist for regression comparisons.
# The importer migrates these player data layouts to the newer LTS packs.
SUPERSEDED_MAC_PLAYERS = ("2020.3.20f1", "2021.3.15f1")


def modern_mac_packs():
    dist = Path(__file__).resolve().parents[1] / "packages/AetherUnity/dist"
    packs = {}
    for line in (dist / "SHA256SUMS").read_text().splitlines():
        checksum, name = line.split()
        match = re.fullmatch(r"mac-mono-(\d+\.\d+\.\d+f\d+)\.zip", name)
        if match and match.group(1) not in SUPERSEDED_MAC_PLAYERS:
            packs[match.group(1)] = (dist / name, checksum)
    return packs


def install_mac_players(helpers, resources, cache, presentation):
    seven = shutil.which("7zz") or shutil.which("7z")
    if not seven:
        raise RuntimeError("Install 7-Zip to unpack Unity's macOS target modules (brew install sevenzip).")
    drawing = drawing_libraries(cache)
    build = mac_compatibility(cache, drawing)
    importer = sha256(helpers / "emuimport")
    catalog = {}
    for version, (revision, module, checksum, modules_digest) in MAC_TARGETS.items():
        package = download(cache, revision, f"TargetSupportInstaller/UnitySetup-{module}-Support-for-Editor-{version}.exe", checksum)
        with tempfile.TemporaryDirectory(dir=cache) as work:
            work = Path(work)
            variation = "*/Variations/macosx64_nondevelopment_mono"
            patterns = [f"{variation}/UnityPlayer.app/*"]
            if modules_digest:
                patterns.append(f"{variation}/Data/Managed/UnityEngine*.dll")
            subprocess.run([seven, "x", "-y", "-bso0", "-bsp0", f"-o{work}", package,
                            *patterns], check=True)
            source, = work.glob(f"{variation}/UnityPlayer.app")
            info = source / "Contents/Info.plist"
            props = plistlib.loads(info.read_bytes())
            if version not in props.get("CFBundleGetInfoString", ""):
                raise ValueError(f"Unexpected engine inside {package.name}")
            props.update(CFBundleExecutable="UnityPlayer", CFBundleIdentifier="org.aetherkiri.unity." + revision)
            info.write_bytes(plistlib.dumps(props))
            entry = stage_mono_player(source, helpers, version, checksum, importer, build, drawing, presentation)
            if modules_digest:
                modules = source.parent / "Data/Managed"
                verify_target_modules(modules, modules_digest)
                target = resources / "managed" / version
                target.parent.mkdir(parents=True, exist_ok=True)
                if target.exists():
                    shutil.rmtree(target)
                modules.rename(target)
                entry["managed"] = version
            catalog[version] = entry
    for version, (archive, checksum) in modern_mac_packs().items():
        if sha256(archive) != checksum:
            raise ValueError(f"Unexpected macOS Mono pack content for {version}")
        with tempfile.TemporaryDirectory(dir=cache) as temp:
            source = Path(temp) / "Player.app"
            with zipfile.ZipFile(archive) as package:
                package.extractall(source)
            modules = resources / "managed" / version
            modules.parent.mkdir(parents=True, exist_ok=True)
            if modules.exists():
                shutil.rmtree(modules)
            (source / "Managed").rename(modules)
            entry = stage_mono_player(source, helpers, version, checksum, importer, build, drawing, presentation)
            entry["managed"] = version
            catalog[version] = entry
    # Incremental exports can still contain players from the previous catalog.
    for version in SUPERSEDED_MAC_PLAYERS:
        for old in (helpers / ("Unity" + version.replace(".", "_") + ".app"), resources / "managed" / version):
            if old.is_dir():
                shutil.rmtree(old)
    resources.mkdir(parents=True, exist_ok=True)
    (resources / "legacy-players.plist").write_bytes(plistlib.dumps(catalog))


def _stream_pkg_payload(source, destination):
    header = source.read(4)
    if header != b"pbzx":
        destination.write(header)
        shutil.copyfileobj(source, destination)
        return
    source.read(8)
    while chunk := source.read(16):
        _, length = struct.unpack(">QQ", chunk)
        if length > 128 << 20:
            raise ValueError("Invalid macOS installer chunk size")
        data = source.read(length)
        if len(data) != length:
            raise ValueError("Truncated macOS installer payload")
        destination.write(lzma.decompress(data) if data.startswith(b"\xfd7zXZ\x00") else data)


def extract_pkg(package, destination, patterns):
    """Extract matching regular files from a Unity macOS .pkg (XAR + pbzx/gzip + CPIO) portably."""
    destination = Path(destination).resolve()

    def iter_payload(stream, offset, length):
        stream.seek(offset)
        end = offset + length
        head = stream.read(4)
        if head == b"pbzx":
            stream.read(8)
            while stream.tell() < end:
                chunk = stream.read(16)
                if len(chunk) < 16:
                    break
                _, comp = struct.unpack(">QQ", chunk)
                if comp > 128 << 20:
                    raise ValueError("Invalid installer chunk size")
                data = stream.read(comp)
                if len(data) != comp:
                    raise ValueError("Truncated installer payload")
                yield lzma.decompress(data) if data.startswith(b"\xfd7zXZ\x00") else data
        elif head[:2] == b"\x1f\x8b":
            stream.seek(offset)
            dec = zlib.decompressobj(16 + zlib.MAX_WBITS)
            remaining = length
            while remaining > 0:
                chunk = stream.read(min(remaining, 1 << 20))
                if not chunk:
                    break
                remaining -= len(chunk)
                out = dec.decompress(chunk)
                if out:
                    yield out
            out = dec.flush()
            if out:
                yield out
        else:
            yield head
            remaining = length - len(head)
            while remaining > 0:
                chunk = stream.read(min(remaining, 1 << 20))
                if not chunk:
                    break
                remaining -= len(chunk)
                yield chunk

    class _ChunkReader:
        def __init__(self, chunks):
            self.chunks = iter(chunks)
            self.buf = bytearray()
            self.pos = 0

        def read(self, count):
            while len(self.buf) - self.pos < count:
                if self.pos:
                    del self.buf[:self.pos]
                    self.pos = 0
                try:
                    self.buf.extend(next(self.chunks))
                except StopIteration:
                    break
            take = min(count, len(self.buf) - self.pos)
            data = bytes(self.buf[self.pos:self.pos + take])
            self.pos += take
            return data

        def skip(self, count):
            while count > 0:
                avail = len(self.buf) - self.pos
                if avail >= count:
                    self.pos += count
                    return
                count -= avail
                self.buf.clear()
                self.pos = 0
                try:
                    self.buf.extend(next(self.chunks))
                except StopIteration:
                    return

    with open(package, "rb") as stream:
        magic, hdr_size, _, toc_comp, _, _ = struct.unpack(">4sHHQQI", stream.read(28))
        if magic != b"xar!":
            raise ValueError(f"Unsupported Unity installer package: {package}")
        stream.seek(hdr_size)
        toc = ET.fromstring(zlib.decompress(stream.read(toc_comp)))
        heap_base = hdr_size + toc_comp

        def find_payload(elem):
            for child in elem.findall("file"):
                if child.findtext("type") == "directory":
                    found = find_payload(child)
                    if found:
                        return found
                elif child.findtext("name") == "Payload":
                    data = child.find("data")
                    return heap_base + int(data.findtext("offset")), int(data.findtext("length"))
            return None

        payload = find_payload(toc.find("toc"))
        if not payload:
            raise ValueError(f"Missing Payload in Unity installer package: {package}")
        reader = _ChunkReader(iter_payload(stream, payload[0], payload[1]))
        extracted = 0
        while True:
            cpio_magic = reader.read(6)
            if not cpio_magic:
                break
            if cpio_magic == b"070707":
                rest = reader.read(70)
                mode = int(rest[12:18], 8)
                namesize = int(rest[53:59], 8)
                filesize = int(rest[59:70], 8)
                name = reader.read(namesize).rstrip(b"\x00").decode("utf-8", "replace")
                file_pad = 0
            elif cpio_magic in (b"070701", b"070702"):
                rest = reader.read(104)
                mode = int(rest[8:16], 16)
                filesize = int(rest[48:56], 16)
                namesize = int(rest[88:96], 16)
                name = reader.read(namesize).rstrip(b"\x00").decode("utf-8", "replace")
                name_pad = (4 - ((110 + namesize) % 4)) % 4
                if name_pad:
                    reader.skip(name_pad)
                file_pad = (4 - (filesize % 4)) % 4
            else:
                raise ValueError(f"Unsupported CPIO archive format in {package}: {cpio_magic!r}")
            if name == "TRAILER!!!":
                break
            want = (mode & 0o170000) == 0o100000 and any(fnmatch.fnmatch(name, pat) for pat in patterns)
            if want:
                rel = name.lstrip("./")
                out = (destination / rel).resolve()
                if not out.is_relative_to(destination):
                    raise ValueError(f"Unsafe installer member path: {name}")
                out.parent.mkdir(parents=True, exist_ok=True)
                data = reader.read(filesize)
                if len(data) != filesize:
                    raise ValueError(f"Truncated installer member: {name}")
                out.write_bytes(data)
                if mode & 0o111:
                    out.chmod(0o755)
                extracted += 1
            else:
                reader.skip(filesize)
            if file_pad:
                reader.skip(file_pad)
        if not extracted:
            raise ValueError(f"No matching Unity player files extracted from {package}")


def ios_sdk(cache, version, release=None):
    """Prepare one device-only player, IL2CPP headers and Xcode trampoline in the build cache."""
    revision, checksum = release or IOS_RELEASES[version]
    modern = not version.startswith(("2017.", "2018."))
    stamp_id = checksum_id(checksum)
    dest = cache / "ios-sdk" / version
    libraries = dest / "Trampoline/Libraries"
    stamp = dest / ".source-sha256"
    archives = ["libiPhone-lib-il2cpp.a"]
    if not modern:
        archives.append("libil2cpp.a")
    elif not version.startswith("2019."):
        archives.append("baselib.a")
    managed_core = (dest / "Variations/il2cpp/Managed/UnityEngine.CoreModule.dll"
                    if modern else dest / "Managed/UnityEngine.CoreModule.dll")
    if (stamp.is_file() and stamp.read_text().strip() == stamp_id and
            all((libraries / name).is_file() for name in archives) and
            (dest / "Trampoline/Data/unity default resources").is_file() and
            managed_core.is_file() and
            ((dest / "il2cpp/libil2cpp/include/il2cpp-api.h").is_file() or
             (dest / "il2cpp/libil2cpp/il2cpp-api.h").is_file()) and
            (dest / "Trampoline/Classes/UnityAppController.mm").is_file()):
        return dest
    package = download(cache, revision, f"MacEditorTargetInstaller/UnitySetup-iOS-Support-for-Editor-{version}.pkg", checksum)
    dest.parent.mkdir(parents=True, exist_ok=True)
    try:
        with tempfile.TemporaryDirectory(dir=dest.parent) as work:
            work = Path(work)
            if modern:
                patterns = [
                    "*il2cpp/libil2cpp/include*",
                    "*il2cpp/libil2cpp/il2cpp-api*.h",
                    "*il2cpp/libil2cpp/il2cpp-config*.h",
                    "*il2cpp/libil2cpp/os/c-api/il2cpp-config*.h",
                    "*Trampoline/Classes*",
                    "*Trampoline/UnityFramework*",
                    "*Trampoline/Data/unity default resources",
                    "*Data/Resources/unity default resources",
                    "*Trampoline/Libraries/libiPhone-lib.a",
                    "*Trampoline/Libraries/*.cpp",
                    "*Trampoline/Libraries/*.h",
                    "*Trampoline/Unity-iPhone.xcodeproj*",
                    "*Variations/il2cpp/Managed/UnityEngine*.dll",
                ]
                patterns.extend("*Trampoline/Libraries/" + name for name in archives)
                extract_pkg(package, work, patterns)
                sdk, = [p.parent for p in work.rglob("Trampoline") if p.is_dir() and (p / "Classes/UnityAppController.mm").is_file()]
            else:
                subprocess.run(["xar", "-xf", package, "TargetSupport.pkg.tmp/Payload"], cwd=work, check=True)
                members = ["./iOSSupport/il2cpp/libil2cpp/include", "./iOSSupport/Trampoline/Classes",
                           "./iOSSupport/Trampoline/Data/unity default resources",
                           "./iOSSupport/Managed/UnityEngine*.dll",
                           "./iOSSupport/Trampoline/Libraries/*.cpp", "./iOSSupport/Trampoline/Libraries/*.h",
                           "./iOSSupport/Trampoline/Unity-iPhone.xcodeproj"]
                members.extend("./iOSSupport/Trampoline/Libraries/" + name for name in archives)
                subprocess.run(["tar", "-xf", "TargetSupport.pkg.tmp/Payload", *members], cwd=work, check=True)
                sdk = work / "iOSSupport"
            if version == "2022.3.17f1":
                # The signed template ships a stray diff marker in PBXHeadersBuildPhase.
                project = sdk / "Trampoline/Unity-iPhone.xcodeproj/project.pbxproj"
                # Omit the two visionOS-only build entries from this device export.
                project.write_bytes(re.sub(rb"(?m)^\+?\s*[0-9A-F]{24} /\* UnityViewControllerBase\+visionos\."
                                           rb"(?:mm in Sources|h in Headers) \*/,", b"", project.read_bytes()))
            # The newer iOS modules moved their defaults out of the trampoline
            # and no longer put the scripting backend in the archive name.
            libs = sdk / "Trampoline/Libraries"
            if not (libs / archives[0]).exists() and (libs / "libiPhone-lib.a").is_file():
                (libs / "libiPhone-lib.a").rename(libs / archives[0])
            defaults = sdk / "Trampoline/Data/unity default resources"
            if not defaults.is_file():
                defaults.parent.mkdir(exist_ok=True)
                (sdk / "Data/Resources/unity default resources").rename(defaults)
            for name in archives:
                lib = libs / name
                archs = subprocess.check_output(["lipo", "-archs", lib], text=True).split()
                if len(archs) > 1 and "arm64" in archs:
                    subprocess.run(["lipo", lib, "-thin", "arm64", "-output", work / name], check=True)
                    (work / name).replace(lib)
            (sdk / stamp.name).write_text(stamp_id + "\n")
            if dest.exists():
                shutil.rmtree(dest)
            if sdk == work:
                dest.mkdir(parents=True)
                for child in list(work.iterdir()):
                    child.rename(dest / child.name)
            else:
                sdk.rename(dest)
    finally:
        package.unlink(missing_ok=True)
    return dest


def ios_sdks(cache):
    """Prepare all device-only players, IL2CPP headers and Xcode trampolines in the build cache."""
    return {version: ios_sdk(cache, version) for version in IOS_RELEASES}


def arm64_uuid(binary):
    # Code signing can change the file digest after the catalog is staged.
    output = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", binary], text=True)
    match = re.search(r"UUID: ([0-9A-Fa-f-]{36}) \(arm64\)", output)
    if not match:
        raise ValueError(f"Missing arm64 Mach-O UUID in {binary}")
    return match[1].lower()


def verify_managed_host(manifest):
    names = set(json.loads(manifest)["names"])
    host = {"EmuHost.dll", "EmuHost.Generated.dll", "HybridCLR.Runtime.dll"}
    if not host.issubset(names) or any(name not in host and not name.startswith("UnityEngine.") for name in names):
        raise ValueError("Expected a generic AetherUnity host without guest assemblies")


def verify_package(app=None, ipa=None):
    """Check both legacy players at the distribution boundary, after signing and packaging."""
    import zipfile
    if app:
        helpers = app / "Contents/Helpers/AetherUnity"
        resources = app / "Contents/Resources/aether-unity"
        verify_architectures(helpers / "EffekseerUnity", "x86_64", "arm64")
        if not (resources / "Effekseer-LICENSE.txt").is_file():
            raise ValueError("Missing Effekseer license")
        catalog = plistlib.loads((resources / "legacy-players.plist").read_bytes())
        expected = set()
        modern = modern_mac_packs()
        checksums = {v: release[2] for v, release in MAC_TARGETS.items()}
        checksums.update({v: spec[1] for v, spec in modern.items()})
        for version, checksum in checksums.items():
            name = "Unity" + version.replace(".", "_") + ".app"
            expected.add(name)
            record = {"sdk": checksum, "backend": "mono", "architecture": "x86_64",
                                         "player": name, "drawing": drawing_fingerprint(helpers / name), "compat": mac_compatibility_fingerprint(helpers / name), "importer": sha256(helpers / "emuimport")}
            if version in modern:
                record["managed"] = version
                with zipfile.ZipFile(modern[version][0]) as pack:
                    modules = resources / "managed" / version
                    expected_modules = {path[8:] for path in pack.namelist() if path.startswith("Managed/")}
                    if {path.name for path in modules.iterdir()} != expected_modules:
                        raise ValueError(f"Unexpected managed assembly set for {version}")
                    for module in expected_modules:
                        if (modules / module).read_bytes() != pack.read("Managed/" + module):
                            raise ValueError(f"Managed assembly mismatch in {version}")
            elif MAC_TARGETS[version][3]:
                verify_target_modules(resources / "managed" / version, MAC_TARGETS[version][3])
                record["managed"] = version
            if catalog.get(version) != record:
                raise ValueError(f"Unexpected macOS player record for {version}")
            player = helpers / name
            verify_mac_presentation(player)
            if (player / "Contents/Resources/Data").exists():
                raise ValueError(f"Found imported game data in the bundled {name}")
            verify_architectures(player / "Contents/MacOS/UnityPlayer", "x86_64")
        if set(catalog) != set(checksums) or {p.name for p in helpers.glob("Unity*.app")} != expected:
            raise ValueError("Unexpected legacy macOS player set")
        if (resources / "pack-id").exists():
            verify_mac_presentation(helpers / "EmuHost.app")
            verify_managed_host((helpers / "EmuHost.app/Contents/Resources/Data/ScriptingAssemblies.json").read_bytes())
        return
    import unity_mobile_il2cpp as mobile
    releases, aliases = mobile.players()
    with zipfile.ZipFile(ipa) as archive, tempfile.TemporaryDirectory() as tmp:
        paths = set(archive.namelist())
        manifest, = [p for p in paths if p.startswith("Payload/") and p.endswith(".app/aether-unity/legacy-players.plist")]
        catalog = plistlib.loads(archive.read(manifest))
        base = manifest.removesuffix("aether-unity/legacy-players.plist")
        prefix = base + "Frameworks/"
        native = plistlib.loads(archive.read(base + "aether-unity/il2cpp-players.plist"))
        if set(native) != set(releases) | set(aliases) or any(native[v] != native[t] for v, t in aliases.items()):
            raise ValueError("Unexpected iOS IL2CPP player versions or aliases")
        versions = set(IOS_RELEASES) | set(releases)
        expected = {ios_framework_name(v) + ".framework" for v in versions}
        if len(expected) != len(versions):
            raise ValueError("Unity iOS player framework name collision")
        for license_name in mobile.LICENSES:
            if not archive.getinfo(base + "aether-unity/" + license_name).file_size:
                raise ValueError("Missing " + license_name)
        # The original HybridCLR host includes its own generic metadata.
        # Only that exact file from the verified host may ship with Aether.
        metadata = "Data/Managed/Metadata/global-metadata.dat"
        bundled = base + "aether-unity/" + metadata
        if any(p != bundled and p.lower().endswith(("/gameassembly.dll", "/global-metadata.dat")) for p in paths):
            raise ValueError("Found imported IL2CPP game data in the iOS app")
        with zipfile.ZipFile(mobile.RUNTIME.parent / "dist" / IOS_IPA) as host:
            if archive.read(bundled) != host.read("Payload/EmuHost.app/" + metadata):
                raise ValueError("The iOS host metadata differs from the generic engine pack")
        data = base + "aether-unity/Data/"
        verify_managed_host(archive.read(data + "ScriptingAssemblies.json"))
        if base + "aether-unity/pack-id" not in paths:
            raise ValueError("Missing iOS managed player manifest")
        if base + "aether-unity/Effekseer-LICENSE.txt" not in paths:
            raise ValueError("Missing Effekseer license")
        for component in ("UnityFramework", "AetherUnityImport", "AetherUnitySteam", "AetherUnityManaged",
                          "AetherUnityCompatibility", "AetherUnityEffekseer", mobile.VM_NAME, mobile.BRIDGE_NAME):
            if prefix + f"{component}.framework/{component}" not in paths:
                raise ValueError(f"Missing iOS runtime component {component}")
        if any(p.startswith((data + "Raw/", data + "StreamingAssets/")) and p.lower().endswith(".dll") for p in paths):
            raise ValueError("Found game assemblies inside the bundled iOS streaming data")
        installed = {p[len(prefix):].split("/")[0] for p in paths
                     if p.startswith(prefix + "AetherUnity") and len(p) > len(prefix + "AetherUnity") and p[len(prefix + "AetherUnity")].isdigit()}
        if installed != expected or set(catalog) != set(IOS_RELEASES):
            raise ValueError("Unexpected legacy iOS player set")
        if any(p.startswith(base + "aether-unity/legacy-games/") for p in paths):
            raise ValueError("Found game-specific data in the iOS player")
        def extract_binary(component):
            binary = Path(tmp) / component
            binary.write_bytes(archive.read(prefix + f"{component}.framework/{component}"))
            verify_architectures(binary, "arm64")
            return binary

        managed = extract_binary("AetherUnityManaged")
        vm = extract_binary(mobile.VM_NAME)
        dispatcher = extract_binary(mobile.BRIDGE_NAME)
        interpreter_id = arm64_uuid(vm)
        importer_id = arm64_uuid(extract_binary("AetherUnityImport"))
        if mobile.ios_api(dispatcher) != mobile.ios_api(managed) & mobile.ios_api(vm):
            raise ValueError("Mismatched Unity scripting dispatch table")
        for binary, entry in ((vm, "_AetherUnityConfigureIL2CPP"), (dispatcher, "_AetherUnityBindScripting")):
            if entry not in subprocess.check_output(["xcrun", "nm", "-gjU", binary], text=True).splitlines():
                raise ValueError(f"Missing {entry} in {binary.name}")
        interpreter = arm64_uuid(managed)
        exports = set(subprocess.check_output(["xcrun", "nm", "-gjU", managed], text=True).splitlines())
        required = {"_AetherUnityConfigureLegacyMono", "_AetherUnityMapLegacyPlugin", "_il2cpp_runtime_invoke",
                    "_il2cpp_field_get_from_reflection", "_il2cpp_field_get_object",
                    "_il2cpp_memory_pool_get_region_size", "_il2cpp_memory_pool_set_region_size",
                    "_il2cpp_add_internal_call", "_il2cpp_unity_liveness_calculation_begin",
                    "_il2cpp_unity_liveness_allocate_struct", "_il2cpp_class_get_userdata_offset",
                    "_SystemNative_Stat2", "_SystemNative_OpenDir", "_SystemNative_LChflagsCanSetHiddenFlag"}
        if not required.issubset(exports) or data + "EmuAOT/mscorlib.dll" not in paths:
            raise ValueError("Incomplete legacy managed runtime")
        for version in sorted(versions):
            name = ios_framework_name(version)
            mono = version in IOS_RELEASES
            checksum = IOS_RELEASES[version][1] if mono else releases[version]["ios"]
            profile = base + f"aether-unity/legacy/{version}/"
            modules = {p.removeprefix(profile + "Managed/") for p in paths if p.startswith(profile + "Managed/") and not p.endswith("/")}
            if not mono and modules:
                raise ValueError(f"Unexpected managed modules in IL2CPP-only SDK {version}")
            if mono and (not {"UnityEngine.dll", "UnityEngine.CoreModule.dll"}.issubset(modules) or any(
                not re.fullmatch(r"UnityEngine(?:\.[A-Za-z0-9_]+)*\.dll", module) for module in modules
            )):
                raise ValueError(f"Unexpected engine modules in the Unity {version} iOS profile")
            defaults = archive.read(profile + "unity default resources")
            expected_fmt = 17 if version.startswith(("2017.", "2018.")) else 21 if version.startswith("2019.") else 22
            head_off = 48 if expected_fmt >= 22 else 20
            if len(defaults) < head_off + 8 or int.from_bytes(defaults[8:12], "big") != expected_fmt:
                raise ValueError(f"Invalid built-in resources for Unity {version}")
            target = defaults.index(b"\0", head_off, head_off + 32) + 1
            if int.from_bytes(defaults[target:target + 4], "little") != 9:
                raise ValueError(f"Unity {version} built-in resources do not target iOS")
            common = {"framework": name, "architecture": "arm64", "sdk": checksum_id(checksum),
                      "defaults": hashlib.sha256(defaults).hexdigest()}
            if mono:
                record = dict(common, backend="mono-interpreter", interpreter=interpreter)
                if version != "2018.2.19f1":
                    record["managed"] = version
                if catalog[version] != record:
                    raise ValueError(f"Unexpected iOS Mono player record for {version}")
            if version in releases:
                record = dict(common, backend="il2cpp", interpreter=interpreter_id,
                              version=version, importer=importer_id, shared=mono)
                if native[version] != record:
                    raise ValueError(f"Unexpected iOS IL2CPP player record for {version}")
            directory = prefix + name + ".framework/"
            for p in paths:
                if p.startswith(directory) and p[len(directory):] not in ("", name, "Info.plist", "PrivacyInfo.xcprivacy") and not p.startswith(directory + "_CodeSignature/"):
                    raise ValueError(f"Unexpected content in {name}: {p}")
            binary = extract_binary(name)
            dependencies = subprocess.check_output(["otool", "-L", binary], text=True)
            if mono and version in releases:
                mobile.verify_ios_dispatch(binary)
            for component in ("AetherUnityManaged" if mono else mobile.VM_NAME, "AetherUnityCompatibility"):
                if f"@rpath/{component}.framework/{component} (" not in dependencies:
                    raise ValueError(f"{name} does not link the embedded {component}")
            symbols = subprocess.check_output(["xcrun", "nm", "-a", binary], stderr=subprocess.DEVNULL)
            if b"g_CodeRegistration" in symbols or b"g_MetadataRegistration" in symbols:
                raise ValueError(f"Found game-specific IL2CPP registration in {name}")


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description="Verify the legacy players in a finished Aether app or IPA.")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--macos-app", type=Path)
    group.add_argument("--ios-ipa", type=Path)
    args = parser.parse_args()
    verify_package(args.macos_app, args.ios_ipa)
