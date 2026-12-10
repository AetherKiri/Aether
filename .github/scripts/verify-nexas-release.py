"""Reject a release package without the linked NeXAS runtime."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tarfile
import tempfile
import zipfile


# The provider's option names and the retail product ID survive release stripping.
REQUIRED_MARKERS = (b"nexas.window_focused\0", b"nexas.focus_held_keys\0", b"furukiss\0")
MACHO = b"\xcf\xfa\xed\xfe"
ELF = b"\x7fELF"
MAC_LIBRARY = "Contents/Frameworks/libaether_kiri_godot.dylib"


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


def ios_executable(info):
    executable = plistlib.loads(info)["CFBundleExecutable"]
    if not executable or executable in {".", ".."} or "/" in executable:
        raise ValueError("Invalid iOS executable name")
    return executable


def verify(path):
    if path.suffix == ".app":
        binary = (path / MAC_LIBRARY if (path / "Contents").is_dir()
                  else path / ios_executable((path / "Info.plist").read_bytes()))
        with binary.open("rb") as image:
            require_image(image, MACHO)
    elif path.suffix == ".pkg":
        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "unpacked"
            subprocess.run(["pkgutil", "--expand-full", path, dest], check=True)
            app, = dest.rglob("Aether.app")
            verify(app)
    elif path.suffix in {".ipa", ".apk", ".zip"}:
        with zipfile.ZipFile(path) as archive:
            magic = MACHO
            if path.suffix == ".ipa":
                info, = [n for n in archive.namelist()
                         if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
                executable = ios_executable(archive.read(info))
                name = info.rsplit("/", 1)[0] + "/" + executable
            elif path.suffix == ".apk":
                name = "lib/arm64-v8a/libaether_kiri_godot.so"
                magic = ELF
            else:
                name, = [n for n in archive.namelist() if n.endswith(".app/" + MAC_LIBRARY)]
            with archive.open(name) as image:
                require_image(image, magic)
    elif path.name.endswith(".tar.gz"):
        with tarfile.open(path) as archive:
            entry, = [item for item in archive if item.isfile() and
                      item.name in ("libaether_kiri_godot.so", "./libaether_kiri_godot.so")]
            with archive.extractfile(entry) as image:
                require_image(image, ELF)
    else:
        raise ValueError(f"Unsupported release package {path}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("A release package is required")
    for package in sys.argv[1:]:
        verify(Path(package))
        print(f"Verified linked NeXAS runtime in {package}")
