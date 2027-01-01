#!/usr/bin/env python3
"""Release completed Apple build trees before the next CI build phase."""

import argparse
from pathlib import Path
import shutil


def ios_prelink_targets(build: Path, export: Path) -> list[Path]:
    # The exported Xcode project links its own combined archive. Keep the
    # staged plugin, vcpkg installs and CMake metadata for subsequent checks.
    for path in (export / "Aether.xcodeproj/project.pbxproj",
                 export / "Aether/bin/ios/debug/libaether_kiri_godot.a"):
        if path.resolve() != path or not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"Expected a local iOS Debug export: {path}")

    return [build / "bridge/godot_extension" / archive for archive in (
        "libaether_kiri_godot.a", "libaether_kiri_godot_merged.a",
    )]


def ios_object_dirs(build: Path) -> list[Path]:
    targets = []
    for child in build.iterdir():
        if child.name != "vcpkg_installed" and not child.is_symlink() and child.is_dir():
            targets.extend(child.glob("**/CMakeFiles/*.dir"))
    return targets


def clean(workspace: Path, stage: str) -> None:
    workspace = workspace.resolve()
    platform, configuration = stage.removesuffix("-prelink").removesuffix("-preexport").split("-")
    export = workspace / "out/godot" / platform / configuration
    build = workspace / "out" / platform / configuration
    # CI owns these generated directories. Refuse redirected paths before
    # removing anything; retained vcpkg installs may themselves be symlinks.
    if build.resolve() != build:
        raise ValueError(f"Refusing symlinked build directory: {build}")
    staged = workspace / "apps/godot_app/bin/ios/debug/libaether_kiri_godot.a"
    if stage == "ios-debug-preexport":
        # libtool has folded both Rust libraries into the staged extension.
        # Keep the plugin archives needed by Godot during export.
        if staged.resolve() != staged or not staged.is_file() or staged.stat().st_size == 0:
            raise ValueError(f"Expected a staged iOS Debug extension: {staged}")
        targets = ios_object_dirs(build) + [
            build / "siglus-rs-target",
            build / "bridge/rfvp_runtime/prepared/target",
        ]
    elif stage == "ios-debug-prelink":
        targets = ios_prelink_targets(build, export) + ios_object_dirs(build)
        # Xcode now owns an independent archive. Reclaim the staging copy
        # before a cold Godot SDK build creates its own large static library.
        if staged.exists() and not staged.is_file():
            raise ValueError(f"Expected a regular iOS archive: {staged}")
        targets.append(staged)
    else:
        artifact = (export / "Aether.app/Contents/MacOS/Aether" if platform == "macos"
                    else export / "Aether-Release-Unsigned.ipa")
        if not artifact.is_file() or artifact.stat().st_size == 0:
            raise ValueError(f"Completed application artifact is missing: {artifact}")
        # Imported package metadata can retain absolute paths into the Release
        # installation even in Debug. CTest also reuses the Debug installation.
        targets = [path for path in build.iterdir() if path.name != "vcpkg_installed"] if build.exists() else []
        targets += [workspace / ".devtools/vcpkg" / name for name in ("buildtrees", "packages")]
    for path in targets:
        if path.resolve() != path:
            raise ValueError(f"Refusing symlinked intermediate directory: {path}")

    before = shutil.disk_usage(workspace).free
    for path in targets:
        if path.is_dir():
            shutil.rmtree(path)
        elif path.exists():
            path.unlink()
    after = shutil.disk_usage(workspace).free
    print(f"Completed {stage} cleanup; free space: {before / 2**30:.1f} -> {after / 2**30:.1f} GiB")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=(
        "ios-release", "ios-debug-preexport", "ios-debug-prelink", "macos-release", "macos-debug",
    ))
    args = parser.parse_args()
    clean(Path.cwd(), args.stage)
