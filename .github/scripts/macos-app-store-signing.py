#!/usr/bin/env python3
"""Sign embedded macOS code and check every executable before packaging."""

import argparse
import mmap
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile


SANDBOX = "com.apple.security.app-sandbox"
INHERIT = "com.apple.security.inherit"
PRIVATE_WINDOW_APIS = (b"CGSSetWindowBackgroundBlurRadius", b"CGSMainConnectionID")


def run(*args):
    return subprocess.run([str(arg) for arg in args], check=True, capture_output=True)


def is_intel_unity_runtime(path, contents, kind):
    parts = path.relative_to(contents).parts
    if len(parts) < 6 or parts[:2] != ("Helpers", "AetherUnity"):
        return False
    # For Intel-only IL2CPP modules the outer launcher is still native.
    # The child and the libraries loaded in its process must share an ABI.
    if parts[2] == "IL2CPP":
        if len(parts) != 7 or parts[4] != "Contents" or parts[3] not in (
                "2018.2.19f1.app", "2018.3.10f1.app", "2019.4.40f1.app"):
            return False
        if kind == "EXECUTE":
            return parts[5:] == ("Helpers", "UnityPlayer")
        libraries = {"GameAssembly.dylib", "libssl.dylib", "libcrypto.dylib"}
        if parts[3] != "2018.2.19f1.app":
            libraries.add("UnityPlayer.dylib")
        return kind == "DYLIB" and parts[5] == "Frameworks" and parts[6] in libraries
    if not (parts[2].startswith("Unity") and parts[2].endswith(".app") and parts[3] == "Contents"):
        return False
    # The universal launcher runs the embedded Intel Unity player and its
    # Intel libraries under Rosetta. The launcher's presentation library is native.
    return ((kind == "EXECUTE" and parts[4:] == ("MacOS", "UnityPlayer"))
            or (kind == "DYLIB" and parts[4] == "Frameworks" and path.name != "libAetherUnityPresentation.dylib"))


def code_files(root, target_arch):
    """Inspect physical files only; resource aliases must not be signed twice."""
    for directory, directories, files in os.walk(root, followlinks=False):
        directories[:] = sorted(
            name for name in directories if not (Path(directory) / name).is_symlink()
        )
        for name in sorted(files):
            path = Path(directory) / name
            if path.is_symlink() or not path.is_file():
                continue
            if b"Mach-O" not in run("file", "-b", path).stdout:
                continue
            architectures = run("lipo", "-archs", path).stdout.decode().split()
            # File extensions and executable permission bits do not distinguish
            # MH_EXECUTE from MH_DYLIB/MH_BUNDLE, especially in universal files.
            lines = iter(run("otool", "-arch", "all", "-hv", path).stdout.decode().splitlines())
            types = []
            for line in lines:
                columns = line.split()
                if columns and columns[0] == "magic" and "filetype" in columns:
                    values = next(lines, "").split()
                    index = columns.index("filetype")
                    if len(values) <= index:
                        raise ValueError(f"Invalid Mach-O header: {path}")
                    types.append(values[index])
            if len(types) != len(architectures) or len(set(types)) != 1:
                raise ValueError(f"Inconsistent Mach-O headers: {path}")
            if types[0] not in {"EXECUTE", "DYLIB", "BUNDLE"}:
                raise ValueError(f"Unsupported packaged Mach-O type {types[0]}: {path}")
            if (target_arch not in architectures and
                    not (architectures == ["x86_64"] and is_intel_unity_runtime(path, root, types[0]))):
                raise ValueError(f"Mac App Store runtime is missing {target_arch}: {path} ({architectures})")
            yield path, architectures, types[0]


def read_entitlements(path, architecture, allow_unsigned=False):
    result = subprocess.run(
        ["codesign", "--display", "--architecture", architecture, "--entitlements", ":-", str(path)],
        capture_output=True,
    )
    if result.returncode:
        if allow_unsigned and b"code object is not signed at all" in result.stderr:
            return {}
        result.check_returncode()
    entitlements = plistlib.loads(result.stdout) if result.stdout.strip() else {}
    if not isinstance(entitlements, dict):
        raise ValueError(f"Entitlements are not a dictionary: {path} ({architecture})")
    return entitlements


def check_inheritance(entitlements, path):
    # Apple requires exactly sandbox + inherit among the App Sandbox keys.
    # https://developer.apple.com/documentation/xcode/embedding-a-helper-tool-in-a-sandboxed-app
    # Hardened Runtime (cs.*) and other existing capabilities are independent.
    # Refuse incompatible input instead of silently discarding permissions.
    incompatible = sorted(
        key for key in entitlements
        if key.startswith("com.apple.security.")
        and not key.startswith("com.apple.security.cs.")
        and key not in {SANDBOX, INHERIT}
    )
    if incompatible:
        raise ValueError(f"Helper has App Sandbox entitlements incompatible with inheritance: {path}: {incompatible}")


def main_executable(app):
    with (app / "Contents/Info.plist").open("rb") as stream:
        return app / "Contents/MacOS" / plistlib.load(stream)["CFBundleExecutable"]


def sign_nested(app, target_arch, identity, keychain):
    app = app.absolute()
    contents = app / "Contents"
    main = main_executable(app)
    # Complete inspection before changing any signatures. All slices must be
    # compatible with the single entitlements plist codesign applies to them.
    code = [entry for entry in code_files(contents, target_arch) if entry[0] != main]
    helpers = {}
    originals = {}
    library_entitlements = {}
    for path, architectures, kind in code:
        originals[path] = {
            arch: read_entitlements(path, arch, allow_unsigned=True) for arch in architectures
        }
        existing = list(originals[path].values())
        if any(entitlements != existing[0] for entitlements in existing[1:]):
            raise ValueError(f"Entitlements differ across architectures: {path}")
        entitlements = existing[0]
        if kind == "EXECUTE":
            check_inheritance(entitlements, path)
            helpers[path] = dict(entitlements, **{SANDBOX: True, INHERIT: True})
        else:
            library_entitlements[path.resolve()] = entitlements

    bundles = {}
    for directory, _, _ in os.walk(contents, followlinks=False):
        bundle = Path(directory)
        if bundle.suffix == ".framework":
            info = bundle / "Resources/Info.plist"
            if not info.is_file():
                info = bundle / "Info.plist"
            with info.open("rb") as stream:
                executable = plistlib.load(stream)["CFBundleExecutable"]
            binary = (bundle / executable).resolve()
            if binary not in library_entitlements:
                raise ValueError(f"Framework executable is not an embedded Mach-O library: {bundle}")
            bundles[bundle] = (library_entitlements[binary], True)
        elif bundle.suffix == ".app":
            binary = main_executable(bundle)
            if binary not in helpers:
                raise ValueError(f"Nested application is missing its Mach-O executable: {bundle}")
            bundles[bundle] = (helpers[binary], False)

    signing_args = ["codesign", "--force", "--sign", identity, "--keychain", keychain, "--timestamp"]
    with tempfile.TemporaryDirectory(prefix="aether-helper-entitlements-") as directory:
        entitlement_file = Path(directory) / "helper.plist"

        def sign(path, entitlements, library=False):
            extra = []
            if entitlements:
                entitlement_file.write_bytes(plistlib.dumps(entitlements))
                extra = ["--entitlements", entitlement_file]
                if library:
                    extra.append("--force-library-entitlements")
            try:
                run(*signing_args, *extra, path)
            except subprocess.CalledProcessError as error:
                # macOS 14 codesign preserves dylib entitlements with
                # --entitlements alone. Only retry an unknown-option error.
                if ("--force-library-entitlements" not in extra or
                        b"unrecognized option `--force-library-entitlements'" not in (error.stderr or b"")):
                    raise
                extra.remove("--force-library-entitlements")
                run(*signing_args, *extra, path)

        # Seal leaves before their enclosing bundles, then the caller signs
        # the main app. Never use --deep for signing.
        for path, _, _ in sorted(code, key=lambda item: len(item[0].parts), reverse=True):
            if path in helpers:
                sign(path, helpers[path])
            else:
                # macOS 15 can drop library entitlements even with metadata
                # preservation. Reapply only the captured original keys.
                sign(path, library_entitlements[path.resolve()], library=True)
        for bundle in sorted(bundles, key=lambda path: len(path.parts), reverse=True):
            entitlements, library = bundles[bundle]
            sign(bundle, entitlements, library=library)
        for path, architectures, kind in code:
            if kind != "EXECUTE":
                for architecture in architectures:
                    if read_entitlements(path, architecture) != originals[path][architecture]:
                        raise ValueError(f"Library entitlements changed during signing: {path} ({architecture})")


def check_window_api_references(path):
    imports = set(run("nm", "-arch", "all", "-u", "-j", path).stdout.splitlines())
    with path.open("rb") as binary, mmap.mmap(binary.fileno(), 0, access=mmap.ACCESS_READ) as image:
        # Also catch a lookup by name in a stripped library or a second slice.
        for name in PRIVATE_WINDOW_APIS:
            if b"_" + name in imports or image.find(name + b"\0") != -1:
                raise ValueError(f"Non-public WindowServer API in {path}: {name.decode()}")


def verify(app, target_arch):
    main = main_executable(app)
    found_main = False
    # Scan all Contents, not only Frameworks, so newly embedded executables
    # cannot escape the check. Libraries, scripts and resource aliases differ.
    for path, architectures, kind in code_files(app / "Contents", target_arch):
        sections = run("otool", "-arch", "all", "-l", path).stdout.splitlines()
        if any(line.split() == [b"sectname", b"__interpose"] for line in sections):
            raise ValueError(f"App Store Connect rejects the __interpose section in {path}")
        check_window_api_references(path)
        if kind != "EXECUTE":
            continue
        run("codesign", "--verify", "--strict", "--all-architectures", path)
        for architecture in architectures:
            entitlements = read_entitlements(path, architecture)
            if entitlements.get(SANDBOX) is not True:
                raise ValueError(f"Signed executable is missing Boolean App Sandbox: {path} ({architecture})")
            if path == main:
                found_main = True
                if entitlements.get(INHERIT):
                    raise ValueError(f"Main application must not inherit a sandbox: {path} ({architecture})")
            else:
                if entitlements.get(INHERIT) is not True:
                    raise ValueError(f"Signed helper is missing Boolean sandbox inheritance: {path} ({architecture})")
                check_inheritance(entitlements, path)
            print(f"Verified App Sandbox: {path.relative_to(app)} ({architecture})")
    if not found_main:
        raise ValueError(f"Main application is not a physical Mach-O executable: {main}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("sign-nested", "verify"))
    parser.add_argument("app", type=Path)
    parser.add_argument("--target-arch", choices=("arm64", "x86_64"), required=True)
    parser.add_argument("--identity")
    parser.add_argument("--keychain")
    args = parser.parse_args()
    if args.action == "sign-nested" and (not args.identity or not args.keychain):
        parser.error("sign-nested requires --identity and --keychain")
    try:
        if args.action == "sign-nested":
            sign_nested(args.app, args.target_arch, args.identity, args.keychain)
        else:
            verify(args.app, args.target_arch)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        details = ""
        if isinstance(error, subprocess.CalledProcessError) and error.stderr:
            details = error.stderr.decode(errors="replace")
        parser.exit(1, f"Mac App Store signing failed: {error}\n{details}")


if __name__ == "__main__":
    main()
