"""Build ReMajiro and its Android context bootstrap in one Rust archive."""

import argparse
import json
import os
from pathlib import Path
import subprocess

from stage_android_notices import stage


def build(cargo, rustc, root, bootstrap, cache, triple, profile, ndk, archive, notices, opensl):
    cache = Path(cache).resolve()
    ndk = Path(ndk)
    api = 24 if opensl else 26
    compiler = ndk / f"{triple}{api}-clang"
    env = dict(os.environ, CARGO_TARGET_DIR=str(cache))
    target = triple.replace("-", "_")
    env.update({
        f"CARGO_TARGET_{target.upper()}_LINKER": str(compiler),
        f"CC_{target}": str(compiler),
        f"CXX_{target}": str(ndk / f"{triple}{api}-clang++"),
        f"AR_{target}": str(ndk / "llvm-ar"),
    })
    command = [
        cargo, "build", "--locked", "--manifest-path", str(Path(root) / "Cargo.toml"),
        "-p", "aether-majiro", "--profile", profile, "--target", triple,
        "--message-format=json-render-diagnostics",
    ]
    if opensl:
        command.extend(["--no-default-features", "--features", "android-oboe"])
    output = subprocess.check_output(command, env=env, text=True)
    artifacts = [json.loads(line) for line in output.splitlines()]
    crates = {}
    for message in artifacts:
        if message["reason"] != "compiler-artifact":
            continue
        name = message["target"]["name"]
        if name in ("aether_majiro", "ndk_context"):
            crates[name], = [filename for filename in message["filenames"] if filename.endswith(".rlib")]
    # This uses Cargo's own rlibs, including the exact ndk-context instance
    # already used by the audio backend. C++ calls the unmangled bootstrap entry.
    subprocess.run([
        rustc, "--edition", "2021", "--target", triple, "--crate-type", "staticlib",
        "--crate-name", "aether_majiro_android", "-C", "opt-level=2",
        "-L", f"dependency={cache / triple / profile / 'deps'}",
        "-L", f"dependency={cache / profile / 'deps'}",
        "--extern", f"aether_majiro={crates['aether_majiro']}",
        "--extern", f"ndk_context={crates['ndk_context']}",
        bootstrap, "-o", archive,
    ], check=True)
    sysroot = subprocess.check_output([rustc, "--print", "sysroot"], text=True).strip()
    stage(artifacts, triple, sysroot, notices)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("cargo", "rustc", "root", "bootstrap", "cache", "triple", "profile",
                 "ndk", "archive", "notices"):
        parser.add_argument(name)
    parser.add_argument("--opensl", action="store_true")
    build(**vars(parser.parse_args()))
