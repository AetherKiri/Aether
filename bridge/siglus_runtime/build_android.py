"""Run a locked Cargo build and stage notices for its Android target libraries."""

import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


NOTICE = re.compile(r"^(COPYING|COPYRIGHT|LICENSE|NOTICE|UNLICENSE)([._-]|$)|^LICENSES$", re.I)
SOURCES = Path(__file__).resolve().parent
MAJIRO = SOURCES.parent / "majiro_runtime" / "licenses"
RFVP = SOURCES.parent / "rfvp_runtime" / "licenses"
ALIASES = {
    "gpu-alloc-0.6.0": "gpu-alloc-0.6.2",
    "gpu-alloc-types-0.3.0": "gpu-alloc-0.6.2",
    "gpu-descriptor-0.2.4": "gpu-descriptor-0.3.2",
    "gpu-descriptor-types-0.1.2": "gpu-descriptor-0.3.2",
    "gpu-descriptor-types-0.2.0": "gpu-descriptor-0.3.2",
    "naga-0.19.2": "naga-26.0.0",
    "naga-0.20.0": "naga-26.0.0",
    "ndk-context-0.1.1": "ndk-0.9.0",
    "ndk-sys-0.5.0+25.2.9519653": "ndk-0.9.0",
    "ndk-sys-0.6.0+11769913": "ndk-0.9.0",
    "profiling-1.0.17": "profiling-1.0.18",
}


def notices_in(directory):
    if not directory.is_dir():
        return []
    return sorted(path for path in directory.iterdir() if NOTICE.match(path.name))


def notices_for(crate, directory, upstream):
    if crate == "epaint-0.28.1":
        fonts = directory / "fonts"
        return notices_in(SOURCES / "licenses/egui-0.28.1") + [
            fonts / name for name in ("OFL.txt", "UFL.txt", "Hack-Regular.txt", "emoji-icon-font-mit-license.txt")
        ]
    if crate in ("ecolor-0.28.1", "emath-0.28.1", "egui-wgpu-0.28.1"):
        return notices_in(SOURCES / "licenses/egui-0.28.1")
    if crate == "eluna_rs-0.1.0":
        # The published Cargo package declares MPL-2.0.
        return [upstream / "LICENSE-MPL-2.0"]
    if crate == "dasp_sample-0.11.0":
        return notices_in(RFVP / crate)
    if re.fullmatch(r"symphonia(?:-[a-z0-9_-]+)?-0\.5\.5", crate):
        return notices_in(RFVP / "symphonia-0.5.5")
    return (notices_in(directory) or notices_in(SOURCES / "licenses" / crate)
            or notices_in(MAJIRO / ALIASES.get(crate, crate)))


def cargo_packages(command, target):
    packages = {}
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as cargo:
        for line in cargo.stdout:
            message = json.loads(line)
            if message["reason"] == "compiler-message":
                sys.stderr.write(message["message"]["rendered"] or "")
            if message["reason"] != "compiler-artifact":
                continue
            package = message["package_id"]
            if not package.startswith("registry+") or not any(
                target in Path(file).parts and file.endswith(".rlib") for file in message["filenames"]
            ):
                continue
            match = re.search(r"#([a-zA-Z0-9_-]+)@([0-9][a-zA-Z0-9.+-]*)$", package)
            if not match:
                raise ValueError(f"Unrecognized Cargo package identifier {package}")
            packages["-".join(match.groups())] = Path(message["manifest_path"]).parent
        if cargo.wait():
            raise subprocess.CalledProcessError(cargo.returncode, command)
    if not packages:
        raise ValueError(f"Cargo reported no target libraries for {target}")
    return packages


def main():
    rustc, target, upstream, output, *command = sys.argv[1:]
    overrides = None
    if command[0] == "--notice-overrides":
        overrides = Path(command[1])
        command = command[2:]
    packages = cargo_packages(command, target)
    upstream, output = Path(upstream), Path(output)
    sysroot = Path(subprocess.check_output([rustc, "--print", "sysroot"], text=True).strip())
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        staged = Path(temporary) / "rust"
        staged.mkdir()
        shutil.copyfile(sysroot / "share/doc/rust/COPYRIGHT-library.html", staged / "rust-std-COPYRIGHT.html")
        for crate, directory in sorted(packages.items()):
            notices = notices_for(crate, directory, upstream)
            if not notices and overrides is not None:
                notices = notices_in(overrides / crate)
            if not notices:
                raise ValueError(f"No license notice for Cargo dependency {crate}")
            destination = staged / "cargo" / crate
            destination.mkdir(parents=True)
            for notice in notices:
                if notice.is_dir():
                    shutil.copytree(notice, destination / notice.name)
                else:
                    shutil.copyfile(notice, destination / notice.name)
        (staged / "cargo-packages.txt").write_text("\n".join(sorted(packages)) + "\n", encoding="utf-8")
        if output.exists():
            shutil.rmtree(output)
        staged.rename(output)


if __name__ == "__main__":
    main()
