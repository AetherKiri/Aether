"""Reject a release package without the linked NeXAS runtime."""
import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import tarfile
import tempfile
import zipfile


# The provider's option names and the retail product ID survive release stripping.
REQUIRED_MARKERS = (b"nexas.window_focused\0", b"nexas.focus_held_keys\0", b"furukiss\0")
MACHO = b"\xcf\xfa\xed\xfe"
ELF = b"\x7fELF"
MAC_LIBRARY = "Contents/Frameworks/libaether_kiri_godot.dylib"
FLUTTER_MAC_LIBRARY = "Contents/Frameworks/libaether_native_host.dylib"
FLUTTER_IOS_LIBRARY = "Frameworks/AetherFlutterNative.framework/AetherFlutterNative"


def require_image(stream, magic):
    if stream.read(4) != magic:
        raise ValueError("Unexpected native image format")
    tail = b""
    missing = set(REQUIRED_MARKERS)
    while missing:
        block = stream.read(1024 * 1024)
        if not block:
            names = ", ".join(marker.rstrip(b"\0").decode("ascii") for marker in sorted(missing))
            raise ValueError(f"Packaged runtime is missing NeXAS markers: {names}")
        data = tail + block
        missing = {marker for marker in missing if marker not in data}
        tail = data[-max(map(len, REQUIRED_MARKERS)):]


def verify(path, *, flutter=False, android_abi="arm64-v8a"):
    mac_library = FLUTTER_MAC_LIBRARY if flutter else MAC_LIBRARY
    if path.suffix == ".app":
        library = FLUTTER_IOS_LIBRARY if flutter and not (path / "Contents").is_dir() else mac_library
        with (path / library).open("rb") as image:
            require_image(image, MACHO)
    elif path.suffix == ".pkg":
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "unpacked"
            subprocess.run(["pkgutil", "--expand-full", path, dest], check=True)
            app, = dest.rglob("Aether Flutter Preview.app" if flutter else "Aether.app")
            verify(app, flutter=flutter)
    elif path.suffix in {".ipa", ".apk", ".zip"}:
        with zipfile.ZipFile(path) as archive:
            magic = MACHO
            if path.suffix == ".ipa":
                info, = [n for n in archive.namelist()
                         if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
                if flutter:
                    executable = FLUTTER_IOS_LIBRARY
                else:
                    executable = plistlib.loads(archive.read(info))["CFBundleExecutable"]
                    if not executable or "/" in executable:
                        raise ValueError("Invalid iOS executable name")
                name = info.rsplit("/", 1)[0] + "/" + executable
            elif path.suffix == ".apk":
                library = "libaether_native_host.so" if flutter else "libaether_kiri_godot.so"
                name = f"lib/{android_abi}/{library}"
                magic = ELF
            else:
                name, = [n for n in archive.namelist() if n.endswith(".app/" + mac_library)]
            with archive.open(name) as image:
                require_image(image, magic)
    elif path.name.endswith(".tar.gz") and not flutter:
        with tarfile.open(path) as archive:
            entry, = [item for item in archive if item.isfile() and
                      item.name in ("libaether_kiri_godot.so", "./libaether_kiri_godot.so")]
            with archive.extractfile(entry) as image:
                require_image(image, ELF)
    else:
        raise ValueError(f"Unsupported release package {path}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--flutter", action="store_true", help="Check the Flutter native host image.")
    parser.add_argument("--android-abi", choices=("arm64-v8a", "x86_64"), default="arm64-v8a")
    parser.add_argument("packages", nargs="+", type=Path)
    args = parser.parse_args()
    for package in args.packages:
        verify(package, flutter=args.flutter, android_abi=args.android_abi)
        print(f"Verified linked NeXAS runtime in {package}")
