"""Collect notices from the locked ReMajiro target build."""

from pathlib import Path
import re
import shutil
import tempfile


NOTICE = re.compile(r"^(COPYING|COPYRIGHT|LICENSE|NOTICE|UNLICENSE)([._-]|$)|^LICENSES$", re.I)
PACKAGE = re.compile(r"#([A-Za-z0-9_-]+)@([0-9][A-Za-z0-9.+-]*)$")
SYMPHONIA = re.compile(r"symphonia(-[a-z0-9_-]+)?-0\.5\.5")
ALIASES = {
    "gpu-alloc-types-0.3.1": "gpu-alloc-0.6.2",
    "gpu-descriptor-types-0.2.0": "gpu-descriptor-0.3.2",
    "ndk-0.8.0": "ndk-0.9.0",
    "ndk-context-0.1.1": "ndk-0.9.0",
    "ndk-sys-0.5.0+25.2.9519653": "ndk-0.9.0",
    "ndk-sys-0.6.0+11769913": "ndk-0.9.0",
    "oboe-sys-0.6.1": "oboe-0.6.1",
    "wgpu-core-deps-windows-linux-android-26.0.0": "naga-26.0.0",
}


def target_dependencies(artifacts, target):
    crates = {}
    for artifact in artifacts:
        if artifact["reason"] != "compiler-artifact":
            continue
        identifier = artifact["package_id"]
        if not identifier.startswith("registry+") or not any(
            target in Path(filename).parts and filename.endswith(".rlib")
            for filename in artifact["filenames"]
        ):
            continue
        match = PACKAGE.search(identifier)
        if match is None:
            raise ValueError(f"Unrecognized Cargo package identifier {identifier}")
        crates["-".join(match.groups())] = Path(artifact["manifest_path"]).parent
    if not crates:
        raise ValueError(f"Cargo reported no ReMajiro runtime dependencies for {target}")
    return crates


def files_in(directory):
    if not directory.is_dir():
        return []
    return sorted(path for path in directory.iterdir() if NOTICE.match(path.name))


def stage(artifacts, target, sysroot, output):
    output = Path(output)
    provider = Path(__file__).resolve().parent
    crates = target_dependencies(artifacts, target)
    with tempfile.TemporaryDirectory(dir=output.parent) as temporary:
        staging = Path(temporary) / "rust"
        staging.mkdir()
        shutil.copyfile(Path(sysroot) / "share/doc/rust/COPYRIGHT-library.html",
                        staging / "rust-std-COPYRIGHT.html")
        for crate, source in sorted(crates.items()):
            notices = files_in(source)
            if not notices:
                if crate == "dasp_sample-0.11.0" or SYMPHONIA.fullmatch(crate):
                    rfvp = provider.parent / "rfvp_runtime" / "licenses"
                    supplement = "symphonia-0.5.5" if SYMPHONIA.fullmatch(crate) else crate
                    notices = files_in(rfvp / supplement)
                else:
                    notices = files_in(provider / "licenses" / ALIASES.get(crate, crate))
            if not notices:
                raise ValueError(f"No license notice staged for Cargo dependency {crate}")
            destination = staging / "cargo" / crate
            destination.mkdir(parents=True)
            for file in notices:
                if file.is_dir():
                    shutil.copytree(file, destination / file.name)
                else:
                    shutil.copyfile(file, destination / file.name)
        (staging / "cargo-packages.txt").write_text("\n".join(sorted(crates)) + "\n", encoding="utf-8")
        if output.exists():
            shutil.rmtree(output)
        staging.rename(output)
