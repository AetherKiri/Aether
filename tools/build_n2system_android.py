#!/usr/bin/env python3
"""Publish the embedded N2System NativeAOT host with the Android NDK."""

import argparse
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tarfile
import tempfile
import urllib.request
import zipfile


VELDRID_REVISION = "d07d54f013203b1d9eb5b0af951e30c20c5d970a"
VELDRID_SHA256 = "b0fe173338e8984330732dcdad00507663b01296dee2597f9f641ca69edc4227"
VELDRID_REPOSITORY = "https://github.com/veldrid2/veldrid2"
VELDRID_SOURCE = f"https://codeload.github.com/veldrid2/veldrid2/tar.gz/{VELDRID_REVISION}"
DEPENDENCIES = Path(__file__).resolve().parent / "dependencies"
VELDRID_PATCH = DEPENDENCIES / "veldrid-android.patch"
VELDRID_TARGETS = DEPENDENCIES / "n2system-android.targets"


def build_android_veldrid(dotnet, provider, dependency_dir):
    patch = VELDRID_PATCH.read_bytes()
    # Include the source and patch identity in the NuGet cache key.
    revision = hashlib.sha256(VELDRID_REVISION.encode() + patch).hexdigest()[:12]
    version = f"1.0.1-aether.android.h{revision}"
    feed = dependency_dir / "veldrid-feed"
    feed.mkdir(parents=True, exist_ok=True)
    package = feed / f"Veldrid.{version}.nupkg"
    if package.is_file():
        return package, version

    archive = dependency_dir / f"veldrid2-{VELDRID_REVISION}.tar.gz"
    with tempfile.TemporaryDirectory(dir=dependency_dir) as folder:
        temp = Path(folder)
        source_archive = archive
        if not archive.is_file():
            source_archive = temp / archive.name
            with urllib.request.urlopen(VELDRID_SOURCE, timeout=60) as response:
                with source_archive.open("wb") as target:
                    shutil.copyfileobj(response, target)
        if hashlib.sha256(source_archive.read_bytes()).hexdigest() != VELDRID_SHA256:
            raise ValueError(f"Veldrid source archive SHA-256 mismatch: {source_archive}")
        if source_archive != archive:
            source_archive.replace(archive)
        with tarfile.open(archive, "r:gz") as upstream:
            # Older Python versions lack filters. The SHA-256 above covers the
            # archive before either extraction path.
            if hasattr(tarfile, "data_filter"):
                upstream.extractall(temp, filter="data")
            else:
                upstream.extractall(temp)

        source = temp / f"veldrid2-{VELDRID_REVISION}"
        project = source / "src/Veldrid/Veldrid.csproj"
        for path in (project, source / "src/Veldrid/Vk/VkGraphicsDevice.cs"):
            path.write_bytes(path.read_bytes().replace(b"\r\n", b"\n"))
        patch_env = dict(os.environ, GIT_CEILING_DIRECTORIES=str(temp))
        subprocess.run(["git", "apply", str(VELDRID_PATCH)], cwd=source, env=patch_env, check=True)
        subprocess.run([
            dotnet, "pack", str(project), "-c", "Release",
            "-p:Version=1.0.0", f"-p:PackageVersion={version}",
            f"-p:RepositoryCommit={VELDRID_REVISION}", f"-p:RepositoryUrl={VELDRID_REPOSITORY}",
            "-p:EmbedUntrackedSources=false",
            f"-p:RestoreSources={provider / 'packages'}%3Bhttps://api.nuget.org/v3/index.json",
            "-o", str(temp),
        ], check=True)
        (temp / package.name).replace(package)
    return package, version


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, required=True)
    parser.add_argument("--ndk", type=Path, required=True)
    parser.add_argument("--abi", choices=("arm64-v8a", "x86_64"), required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--dotnet", default="dotnet")
    parser.add_argument("--configuration", default="Release")
    parser.add_argument("--font", type=Path)
    parser.add_argument("--api", type=int, default=24)
    parser.add_argument("--patch-vulkan-loader", action="store_true")
    args = parser.parse_args()
    if args.api < 21:
        parser.error("64-bit Android NativeAOT requires Android API 21 or newer")
    host = {"Darwin": "darwin-x86_64", "Linux": "linux-x86_64"}.get(platform.system())
    if host is None:
        parser.error(f"unsupported Android NDK build host: {platform.system()}")
    toolchain = args.ndk.resolve() / "toolchains" / "llvm" / "prebuilt" / host
    compiler = toolchain / "bin" / "clang"
    if not compiler.is_file():
        parser.error(f"Android NDK compiler does not exist: {compiler}")
    if not args.project.is_file():
        parser.error(f"N2System host project does not exist: {args.project}")
    if args.font is not None and not args.font.is_file():
        parser.error(f"runtime font does not exist: {args.font}")
    arch = "arm64" if args.abi == "arm64-v8a" else "x64"
    target_arch = "aarch64" if arch == "arm64" else "x86_64"
    rid = f"linux-bionic-{arch}"
    environment = os.environ.copy()
    environment["PATH"] = str(toolchain / "bin") + os.pathsep + environment.get("PATH", "")
    command = [
        args.dotnet, "publish", str(args.project.resolve()),
        "-c", args.configuration, "-r", rid,
        f"-p:NativeRid={rid}", "-p:PublishAotUsingRuntimePack=true",
        f"-p:CppCompilerAndLinker={compiler}",
        f"-p:CppLibCreator={toolchain / 'bin' / 'llvm-ar'}",
        f"-p:AetherAndroidTargetTriple={target_arch}-linux-android{args.api}",
        "-o", str(args.output.resolve()),
    ]
    if args.font is not None:
        command.append(f"-p:AetherRuntimeCjkFontPath={args.font.resolve()}")
    if args.patch_vulkan_loader:
        args.output.mkdir(parents=True, exist_ok=True)
        package, version = build_android_veldrid(
            args.dotnet, args.project.resolve().parents[1], args.output.resolve().parent
        )
        with zipfile.ZipFile(package) as dependency:
            (args.output / "aether-n2system-veldrid-license.txt").write_bytes(dependency.read("LICENSE"))
        command.extend([
            f"-p:CustomBeforeMicrosoftCommonTargets={VELDRID_TARGETS}",
            f"-p:AetherVeldridPackageSource={package.parent}",
            f"-p:AetherVeldridPackageVersion={version}",
        ])
    subprocess.run(command, check=True, env=environment)
    # Android's package manager and linker expect lib*.so in the APK's ABI
    # directory, whereas NativeAOT names its output after AssemblyName.
    source = args.output / "aether_n2system.so"
    if not source.is_file():
        parser.error(f"NativeAOT did not publish the expected shared library: {source}")
    shutil.copy2(source, args.output / "libaether_n2system.so")


if __name__ == "__main__":
    main()
