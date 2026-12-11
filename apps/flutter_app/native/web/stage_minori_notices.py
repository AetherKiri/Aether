"""Copy notices for the target artifacts of a locked Minori Cargo build."""

import argparse
import json
from pathlib import Path
import re
import shutil
import tempfile

TARGET = "/wasm32-unknown-emscripten/"
NOTICE = re.compile(r"^(COPYING|COPYRIGHT|LICENSE|NOTICE|UNLICENSE)([._-]|$)|^LICENSES$", re.I)


def target_crates(artifacts):
    crates = {}
    with artifacts.open(encoding="utf-8") as source:
        for line in source:
            artifact = json.loads(line)
            if artifact["reason"] != "compiler-artifact":
                continue
            package = artifact["package_id"]
            if not package.startswith("registry+") or not any(
                TARGET in path.replace("\\", "/") and path.endswith(".rlib")
                for path in artifact["filenames"]
            ):
                continue
            match = re.search(r"#([A-Za-z0-9_-]+)@([0-9][A-Za-z0-9.+-]*)$", package)
            if not match:
                raise ValueError(f"Unrecognized Cargo package identifier {package}")
            crates["-".join(match.groups())] = Path(artifact["manifest_path"]).parent
    if not crates:
        raise ValueError("Cargo reported no Minori Web runtime dependencies")
    return crates


def stage(artifacts, minori, sysroot, output):
    crates = target_crates(artifacts)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        staging = Path(temporary) / "minori"
        staging.mkdir()
        shutil.copyfile(minori / "LICENSE", staging / "AetherMinori.txt")
        shutil.copyfile(sysroot / "share/doc/rust/COPYRIGHT-library.html",
                        staging / "rust-std-COPYRIGHT.html")
        for crate, source in sorted(crates.items()):
            notices = [file for file in source.iterdir() if NOTICE.match(file.name)]
            if not notices:
                raise ValueError(f"No notice found for Minori Web dependency {crate}")
            directory = staging / "cargo" / crate
            directory.mkdir(parents=True)
            for file in notices:
                destination = directory / file.name
                if file.is_dir():
                    shutil.copytree(file, destination)
                else:
                    shutil.copyfile(file, destination)
        (staging / "cargo-packages.txt").write_text("\n".join(sorted(crates)) + "\n", encoding="utf-8")
        if output.exists():
            shutil.rmtree(output)
        staging.rename(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ["artifacts", "minori", "sysroot", "output"]:
        parser.add_argument(name, type=Path)
    stage(**vars(parser.parse_args()))


if __name__ == "__main__":
    main()
