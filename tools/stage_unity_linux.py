"""Build the Linux Mono import tools and package the matching Unity standalone players."""
import argparse
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET

from stage_aether_unity import compiler_source, digest
from unity_legacy_sdk import RELEASES, download
from unity_linux_guest import install_guest

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = ROOT / "packages/AetherUnity"
LINUX_MODULES = {
    "2017.4.8f1": "dd4d872bbf77c83c390d1f4d7ec8f63a8790c90f3dd20e506d26102989f342d9",
    "2018.2.19f1": "97f807a20867eaca57cbb66b0cc320758167d60defd4aa2030df4d22036a7621",
}


def configure_mono(config, drawing_soname):
    xml = ET.parse(config)
    library = "libAetherUnityCompatibility.so"
    apis = {
        "user32": ("GetActiveWindow", "GetForegroundWindow", "FindWindow", "FindWindowA", "FindWindowW",
                   "GetClientRect", "GetWindowRect", "GetCursorPos", "SetCursorPos", "ClientToScreen",
                   "MoveWindow", "SetWindowPos", "ShowWindow", "IsIconic", "SetWindowText", "SetWindowTextA",
                   "SetWindowTextW", "GetWindowLong", "GetWindowLongPtr", "SetWindowLong", "SetWindowLongPtr",
                   "CallWindowProc", "DefWindowProc"),
        "kernel32": ("GetUserDefaultUILanguage",),
    }
    for module, symbols in apis.items():
        for spelling in (module, module + ".dll"):
            mapping = ET.SubElement(xml.getroot(), "dllmap", dll="i:" + spelling)
            for symbol in symbols:
                ET.SubElement(mapping, "dllentry", dll=library, name=symbol, target=symbol)
    for name in ("gdiplus", "gdiplus.dll", "libgdiplus", "libgdiplus.so.0"):
        mapping = ET.SubElement(xml.getroot(), "dllmap", dll="i:" + name, target=drawing_soname)
        ET.SubElement(mapping, "dllentry", name="GdipCreateBitmapFromScan0",
                      target="AetherCreateBitmapFromScan0", dll="libAetherUnityDrawing.so")
    xml.write(config, encoding="utf-8", xml_declaration=False)


def install_players(destination, cache, drawing_soname):
    seven = shutil.which("7zz") or shutil.which("7z")
    if not seven:
        raise RuntimeError("7-Zip is required to unpack the Unity Linux build modules")
    tools = [destination / "emuimport", destination / "aether-unity-host", *sorted(destination.rglob("libAetherUnity*.so"))]
    recipe = digest(Path(__file__)) + "".join(digest(path) for path in tools)
    for version, checksum in LINUX_MODULES.items():
        package = download(cache, RELEASES[version][0],
                           f"TargetSupportInstaller/UnitySetup-Linux-Support-for-Editor-{version}.exe", checksum)
        variation = "linux64_withgfx_nondevelopment_mono"
        with tempfile.TemporaryDirectory(dir=cache) as work:
            subprocess.run([seven, "x", "-y", "-bso0", "-bsp0", "-o" + work, package,
                            "*/Variations/" + variation + "/*"], check=True)
            player, = Path(work).rglob(variation)
            kit = destination / version
            kit.mkdir()
            shutil.copy2(player / "LinuxPlayer", kit)
            (kit / "LinuxPlayer").chmod(0o755)
            # Keep the game's original desktop managed assemblies, including its class-library profile.
            # Only the platform libraries and default resources come from the SDK.
            for name in ("Resources", "Mono", "MonoBleedingEdge", "Plugins"):
                shutil.copytree(player / "Data" / name, kit / "Data" / name)
            for config in (kit / "Data").glob("Mono*/etc/mono/config"):
                configure_mono(config, drawing_soname)
            (kit / "pack-id").write_text(checksum + recipe + "\n")


def build_component(source, target, build, flags, env):
    subprocess.run(["cmake", "-S", source, "-B", build, "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release", *flags],
                   env=env, check=True)
    subprocess.run(["cmake", "--build", build, "--target", *target, "--parallel", "6"], env=env, check=True)


def stage_dependencies(files, prefix, destination, staged):
    directory = (prefix / "lib").resolve()
    env = dict(os.environ, LD_LIBRARY_PATH=str(directory))
    for binary in files:
        output = subprocess.check_output(["ldd", binary], env=env, text=True)
        for row in output.splitlines():
            name, sep, resolved = row.strip().partition(" => ")
            if sep and resolved == "not found":
                raise RuntimeError(f"{binary.name} cannot load {name}")
            path = Path(resolved.split(" (")[0])
            if not sep or not path.is_absolute() or not path.resolve().is_relative_to(directory):
                continue
            target = staged / "lib" / name
            if not (destination / name).exists() and not target.exists():
                shutil.copy2(path, target)
                subprocess.run(["patchelf", "--set-rpath", "$ORIGIN:$ORIGIN/../..", target], check=True)


def stage(destination, cache, prefix=None):
    if not (PACKAGE / "runtime/CMakeLists.txt").is_file():
        return
    cache.mkdir(parents=True, exist_ok=True)
    env = os.environ.copy()
    flags = []
    if prefix:
        flags.append("-DCMAKE_PREFIX_PATH=" + str(prefix))
        env["PKG_CONFIG_PATH"] = str(prefix / "lib/pkgconfig") + ":" + env.get("PKG_CONFIG_PATH", "")
    importer = cache / "linux-importer"
    host = cache / "linux-host"
    compat = cache / "linux-compat"
    build_component(PACKAGE / "runtime", ["emuimport"], importer,
                    [*flags, "-DHLSLCC=" + str(compiler_source(cache))], env)
    build_component(ROOT / "bridge/unity_runtime", ["aether-unity-host"], host, flags, env)
    arm = platform.machine() in ("aarch64", "arm64")
    binaries = [importer / "emuimport", host / "aether-unity-host"]
    if not arm:
        build_component(PACKAGE / "runtime", ["AetherUnityCompatibility", "AetherUnityDrawing"], compat,
                        [*flags, "-DAETHER_UNITY_COMPONENT=desktop-compat"], env)
        binaries.extend(sorted(compat.glob("libAetherUnity*.so")))
    destination.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination) as temp:
        staged = Path(temp) / "aether-unity"
        (staged / "lib").mkdir(parents=True)
        for path in binaries:
            folder = staged / "lib" if path.suffix == ".so" else staged
            output = Path(shutil.copy2(path, folder))
            rpath = "$ORIGIN:$ORIGIN/../.." if path.suffix == ".so" else "$ORIGIN/lib:$ORIGIN/.."
            subprocess.run(["patchelf", "--set-rpath", rpath, output], check=True)
        if prefix:
            stage_dependencies(binaries, prefix, destination, staged)
        drawing_soname = "libgdiplus.so.0"
        if arm:
            install_guest(staged, cache, PACKAGE / "runtime")
        else:
            needed = subprocess.check_output(["patchelf", "--print-needed", staged / "lib/libAetherUnityDrawing.so"], text=True)
            drawing_soname, = [name for name in needed.splitlines() if "gdiplus" in name]
        install_players(staged, cache, drawing_soname)
        final = destination / staged.name
        old = Path(temp) / "previous"
        if final.exists():
            final.rename(old)
        try:
            staged.rename(final)
        except OSError:
            if old.exists(): old.rename(final)
            raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--destination", required=True, type=Path)
    parser.add_argument("--prefix", type=Path)
    args = parser.parse_args()
    stage(args.destination.resolve(), Path(os.environ.get("AETHER_UNITY_BUILD_CACHE", ROOT / "out/aether-unity")).resolve(), args.prefix)
