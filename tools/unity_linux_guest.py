"""Collect the amd64 user-space libraries needed by the legacy player on arm64 Linux."""
import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

# Multi-architecture Debian bookworm-slim manifest. The build container is native arm64.
IMAGE = "debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e"
MULTIARCH = Path("/usr/lib/x86_64-linux-gnu")
# SDL, FMOD, iconv and Mesa open these at runtime; they do not appear in the player's DT_NEEDED.
DYNAMIC = (
    "libX11.so.6 libXcursor.so.1 libXi.so.6 libXinerama.so.1 libXrandr.so.2 libXss.so.1 libXxf86vm.so.1 "
    "libGL.so.1 libGLX_mesa.so.0 libasound.so.2 libpulse.so.0 libpulse-simple.so.0 libudev.so.1 "
    "libdl.so.2 librt.so.1 libpthread.so.0 libgdiplus.so.0 libnss_files.so.2"
).split()


def collect(output, compat, qemu):
    sysroot = output / "sysroot"
    dest = sysroot / MULTIARCH.relative_to("/")
    dest.mkdir(parents=True)
    # Debian's libgdiplus uses /usr/lib even when installed for a foreign architecture.
    search = [compat, MULTIARCH, MULTIARCH / "pulseaudio", MULTIARCH / "gconv", Path("/usr/lib")]
    files = []
    copied = {}
    inodes = {}
    owners = {"qemu-user-static"}

    def add(source, relative=None):
        real = source.resolve(strict=True)
        target = dest / (relative or source.name)
        if target.exists():
            return
        target.parent.mkdir(parents=True, exist_ok=True)
        info = real.stat()
        key = (info.st_dev, info.st_ino)
        if key in inodes:
            target.symlink_to(os.path.relpath(inodes[key], target.parent))
        else:
            shutil.copy2(real, target)
            copied[real] = target
            inodes[key] = target
            files.append(real)

    for name in [*DYNAMIC, "libAetherUnityCompatibility.so", "libAetherUnityDrawing.so", "ld-linux-x86-64.so.2"]:
        source = next((root / name for root in search if (root / name).is_file()), None)
        if source is None:
            raise RuntimeError(f"Missing player library {name}")
        add(source)
    for module in (MULTIARCH / "dri").glob("*_dri.so"):
        add(module, "dri/" + module.name)
    for module in (MULTIARCH / "gconv").glob("*.so"):
        add(module, "gconv/" + module.name)
    while files:
        source = files.pop()
        dynamic = subprocess.check_output(["readelf", "-d", source], text=True)
        for name in re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", dynamic):
            path = next((d / name for d in search if (d / name).is_file()), None)
            if path is None:
                raise RuntimeError(f"Missing amd64 dependency {name} for {source}")
            add(path, path.relative_to(MULTIARCH) if path.is_relative_to(MULTIARCH) else name)

    for source in sorted(copied):
        if source.is_relative_to(compat):
            continue
        lookup = subprocess.run(["dpkg-query", "-S", str(source)], text=True, capture_output=True)
        if lookup.returncode:
            lookup = subprocess.run(["dpkg-query", "-S", str(source).removeprefix("/usr")], text=True,
                                    capture_output=True, check=True)
        owners.add(lookup.stdout.split(": ", 1)[0].split(":")[0])
    for name in ["gconv-modules", "gconv-modules.d"]:
        source = MULTIARCH / "gconv" / name
        if source.is_dir():
            shutil.copytree(source, dest / "gconv" / name)
        else:
            shutil.copy2(source, dest / "gconv" / name)
    (sysroot / "lib64").mkdir()
    (sysroot / "lib64/ld-linux-x86-64.so.2").symlink_to("../usr/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2")
    (sysroot / "lib").symlink_to("usr/lib")
    shutil.copy2(qemu, output / "qemu-x86_64")
    licenses = output / "licenses"
    licenses.mkdir()
    for package in sorted(owners):
        shutil.copy2(Path("/usr/share/doc") / package / "copyright", licenses / package)


def build(output, runtime):
    subprocess.run(["dpkg", "--add-architecture", "amd64"], check=True)
    subprocess.run(["apt-get", "update", "-qq"], check=True)
    packages = ("cmake ninja-build pkg-config g++-x86-64-linux-gnu binutils qemu-user-static "
                "libx11-dev:amd64 libopusfile-dev:amd64 libwebp-dev:amd64 libgdiplus:amd64 "
                "libgl1-mesa-dri:amd64 libglx-mesa0:amd64 libgl1:amd64 libasound2:amd64 libpulse0:amd64 "
                "libudev1:amd64 libxcursor1:amd64 libxi6:amd64 libxinerama1:amd64 libxrandr2:amd64 "
                "libxss1:amd64 libxxf86vm1:amd64").split()
    subprocess.run(["apt-get", "install", "-y", "--no-install-recommends", *packages], check=True)
    with tempfile.TemporaryDirectory() as tmp:
        compat = Path(tmp)
        env = dict(os.environ, PKG_CONFIG_LIBDIR=str(MULTIARCH / "pkgconfig") + ":/usr/share/pkgconfig")
        subprocess.run(["cmake", "-S", runtime, "-B", compat, "-G", "Ninja", "-DCMAKE_BUILD_TYPE=Release",
                        "-DAETHER_UNITY_COMPONENT=desktop-compat", "-DCMAKE_SYSTEM_NAME=Linux",
                        "-DCMAKE_C_COMPILER=x86_64-linux-gnu-gcc", "-DCMAKE_CXX_COMPILER=x86_64-linux-gnu-g++",
                        "-DUNITY_GDIPLUS=/usr/lib/libgdiplus.so.0"], env=env, check=True)
        subprocess.run(["cmake", "--build", compat, "--parallel", "4"], env=env, check=True)
        collect(output, compat, Path("/usr/bin/qemu-x86_64-static"))


def install_guest(destination, cache, runtime):
    script = Path(__file__).resolve()
    stamp = hashlib.sha256(script.read_bytes())
    for path in sorted([runtime / "CMakeLists.txt", *list((runtime / "desktop").glob("*.*")),
                        runtime / "apple/drawing.cpp", runtime / "apple/media.cpp"]):
        stamp.update(path.read_bytes())
    archive = cache / ("linux-amd64-player-libraries-" + stamp.hexdigest()[:16] + ".tar.gz")
    if not archive.is_file():
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            out = Path(tmp)
            # Use the guest architecture only for the two compatibility libraries. All build tools run natively.
            subprocess.run(["docker", "run", "--rm", "--platform", "linux/arm64", "-e", "DEBIAN_FRONTEND=noninteractive",
                            "-v", f"{runtime}:/runtime:ro", "-v", f"{script}:/collect.py:ro", "-v", f"{out}:/out",
                            IMAGE, "sh", "-ec", "apt-get update -qq && apt-get install -y --no-install-recommends python3 && "
                            "python3 /collect.py --build /tmp/x86_64 /runtime && tar czf /out/guest.tgz -C /tmp x86_64"], check=True)
            os.replace(out / "guest.tgz", archive)
    with tarfile.open(archive) as tar:
        tar.extractall(destination, filter="data")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", nargs=2, type=Path, metavar=("OUTPUT", "RUNTIME"))
    parser.add_argument("--collect", nargs=3, type=Path, metavar=("OUTPUT", "COMPAT", "QEMU"))
    args = parser.parse_args()
    if args.build:
        build(*args.build)
    elif args.collect:
        collect(*args.collect)
    else:
        parser.error("select --build or --collect")
