"""Stage notices for the dependencies built into the pinned CMVS host."""

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


NOTICE = re.compile(r"^(COPYING|COPYRIGHT|LICENSE|NOTICE|UNLICENSE)([._-]|$)|^LICENSES$", re.I)


def stage(source, cargo_dir, target, cargo, rustc, output):
    build = subprocess.check_output(
        [cargo, "build", "--locked", "--manifest-path", str(source / "Cargo.toml"),
         "-p", "cmvs-host", "--lib", "--release", "--target", target, "--message-format=json"],
        cwd=source, text=True,
        env={**os.environ, "RUSTC": rustc, "CARGO_TARGET_DIR": str(cargo_dir),
             "CARGO_PROFILE_RELEASE_DEBUG": "1"},
    )
    crates = {}
    for line in build.splitlines():
        artifact = json.loads(line)
        if artifact["reason"] != "compiler-artifact":
            continue
        package = artifact["package_id"]
        if package.startswith("registry+") and any(
            target in Path(filename).parts and filename.endswith(".rlib")
            for filename in artifact["filenames"]
        ):
            match = re.search(r"#([A-Za-z0-9_-]+)@([0-9][A-Za-z0-9.+-]*)$", package)
            if not match:
                raise ValueError(f"Unrecognized Cargo package identifier {package}")
            crates["-".join(match.groups())] = Path(artifact["manifest_path"]).parent
    if not crates:
        raise ValueError(f"Cargo reported no CMVS runtime dependencies for {target}")

    sysroot = Path(subprocess.check_output([rustc, "--print", "sysroot"], text=True).strip())
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        staging = Path(temporary) / "cmvs"
        staging.mkdir()
        for name in ("LICENSE-APACHE", "LICENSE-MIT", "THIRD_PARTY_NOTICES.txt"):
            shutil.copyfile(source / name, staging / name)
        shutil.copyfile(sysroot / "share/doc/rust/COPYRIGHT-library.html",
                        staging / "rust-std-COPYRIGHT.html")
        for crate, directory in sorted(crates.items()):
            notices = sorted(path for path in directory.iterdir() if NOTICE.match(path.name))
            if not notices and crate == "dasp_sample-0.11.0":
                supplement = Path(__file__).resolve().parents[1] / "rfvp_runtime/licenses" / crate
                notices = sorted(path for path in supplement.iterdir() if NOTICE.match(path.name))
            if not notices:
                raise ValueError(f"No notice found for CMVS dependency {crate}")
            destination = staging / "cargo" / crate
            destination.mkdir(parents=True)
            for notice in notices:
                if notice.is_dir():
                    shutil.copytree(notice, destination / notice.name)
                else:
                    shutil.copyfile(notice, destination / notice.name)
        (staging / "cargo-packages.txt").write_text("\n".join(sorted(crates)) + "\n", encoding="utf-8")
        if output.exists():
            shutil.rmtree(output)
        staging.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("cargo_dir", type=Path)
    parser.add_argument("target")
    parser.add_argument("cargo")
    parser.add_argument("rustc")
    parser.add_argument("output", type=Path)
    stage(**vars(parser.parse_args()))
