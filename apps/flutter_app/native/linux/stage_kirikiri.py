"""Stage the optional Linux runtime with its vcpkg ELF dependencies."""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def elf_dependencies(library, env, *, relocate=False):
    arguments = ["ldd", "-r"] if relocate else ["ldd"]
    result = subprocess.run(
        [*arguments, str(library)], env=env, capture_output=True, text=True
    )
    diagnostic = result.stdout + result.stderr
    if result.returncode or "undefined symbol:" in diagnostic:
        raise RuntimeError(f"{library.name}: ldd failed: {diagnostic.strip()}")
    for line in result.stdout.splitlines():
        name, arrow, resolved = line.strip().partition(" => ")
        if not arrow:
            if not name.startswith("/"):
                continue
            resolved = name
            name = name.rsplit(" (", 1)[0]
        if resolved == "not found":
            raise RuntimeError(f"{library.name}: could not resolve {name}")
        yield name, Path(resolved.rsplit(" (", 1)[0])


def stage_libraries(build, prefix, destination):
    libraries = [
        build / "abi/libengine_api.so",
        build / "bridge/native_host/libaether_native_host.so",
    ]
    if (build / "flash-runtime-publish.txt").read_text().strip() == "ON":
        libraries.append(build / "bridge/native_host/libaether_flash_session.so")
    entis_manifest = build / "entisgls-runtime-path.txt"
    if entis_manifest.exists():
        entis = entis_manifest.read_text().strip()
        if entis:
            libraries.append(Path(entis))

    env = dict(os.environ, LC_ALL="C")
    env.pop("LD_PRELOAD", None)
    env.pop("LD_AUDIT", None)
    library_dirs = list(dict.fromkeys(library.parent for library in libraries))
    search = dict(env, LD_LIBRARY_PATH=":".join(map(str, [prefix / "lib", *library_dirs])))
    staged = {library.name: library for library in libraries}
    installed = set()
    for library in libraries:
        for name, path in elf_dependencies(library, search):
            path = path.resolve(strict=True)
            if prefix not in path.parents:
                continue
            if name != Path(name).name:
                raise RuntimeError(f"{library.name} has an absolute ELF dependency: {name}")
            original = staged.setdefault(name, path)
            if original != path:
                raise RuntimeError(f"Two distinct libraries resolve to {name}")
            installed.add(f"x64-linux/{path.relative_to(prefix).as_posix()}")

    destination.mkdir()
    for name, library in staged.items():
        target = destination / name
        needed = subprocess.check_output(["patchelf", "--print-needed", str(library)], text=True)
        for dependency in needed.splitlines():
            if dependency != Path(dependency).name:
                raise RuntimeError(f"{library.name} has an absolute ELF dependency: {dependency}")
        shutil.copy2(library, target)
        subprocess.run(["patchelf", "--set-rpath", "$ORIGIN", str(target)], check=True)

    env.pop("LD_LIBRARY_PATH", None)
    for library in destination.iterdir():
        for name, path in elf_dependencies(library, env, relocate=True):
            resolved = path.resolve(strict=True)
            if resolved.parent != destination and (
                prefix in resolved.parents or build in resolved.parents or Path(name).name in staged
            ):
                raise RuntimeError(f"{library.name}: unresolved bundle path {path}")
    return installed


def stage_notices(prefix, installed, destination):
    flutter_native = Path(__file__).resolve().parent
    manifest = json.loads((flutter_native / "vcpkg.json").read_text())
    ports = {
        entry if isinstance(entry, str) else entry["name"]
        for entry in manifest["dependencies"]
    }
    for file in (prefix.parent / "vcpkg/info").glob("*_x64-linux.list"):
        if file.name.startswith("."):
            continue
        if installed.intersection(file.read_text().splitlines()):
            ports.add(file.name.split("_", 1)[0])

    destination.mkdir()
    for port in sorted(ports):
        notice = prefix / "share" / port / "copyright"
        if not notice.is_file():
            raise RuntimeError(f"{port}: missing vcpkg copyright notice in {prefix}")
        shutil.copy2(notice, destination / f"{port}.txt")

    root = flutter_native.parents[3]
    for source, name in [
        ("packages/AetherKrkr/LICENSE", "AetherKrkr.txt"),
        ("packages/psdfile/external/psdparse/LICENSE", "psdparse.txt"),
    ]:
        shutil.copy2(root / source, destination / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("prefix", type=Path)
    args = parser.parse_args()
    build = args.build.resolve(strict=True)
    prefix = args.prefix.resolve(strict=True)
    publish = build / "kirikiri-bundle"
    with tempfile.TemporaryDirectory(prefix="stage-kirikiri-", dir=build) as temporary:
        bundle = Path(temporary) / "bundle"
        bundle.mkdir()
        installed = stage_libraries(build, prefix, bundle / "lib")
        stage_notices(prefix, installed, bundle / "licenses")
        previous = Path(temporary) / "previous"
        if publish.exists():
            publish.rename(previous)
        try:
            bundle.rename(publish)
        except OSError:
            if previous.exists():
                previous.rename(publish)
            raise


if __name__ == "__main__":
    main()
