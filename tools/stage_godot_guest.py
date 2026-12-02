"""Stage the optional project player and install the matching Godot host."""
import argparse
import os
from pathlib import Path
import runpy
import shutil
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "apps/godot_app"
PRIVATE = ROOT / "packages/AetherInternal/src/godot_guest"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--platform", choices=("macos", "ios", "android", "linuxbsd", "windows", "web"))
    parser.add_argument("--arch")
    parser.add_argument("--mode", choices=("debug", "release"))
    parser.add_argument("--output", type=Path)
    parser.add_argument("--template-dir", type=Path)
    parser.add_argument("--simulator", action="store_true")
    args = parser.parse_args()
    if args.platform and not (args.arch and args.mode and args.output):
        parser.error("--platform needs --arch, --mode and --output")
    if args.platform == "android" and not args.template_dir:
        parser.error("Android needs --template-dir")
    enabled = (PRIVATE / "stage.py").is_file() and os.environ.get("AETHERKIRI_ENABLE_INTERNAL", "ON").upper() not in ("OFF", "FALSE", "0")
    if not enabled:
        shutil.rmtree(PROJECT / "godot_guest_runtime", ignore_errors=True)
        if args.platform == "android":
            # A reused Gradle tree may still contain the internal native binary.
            member = "libs/" + args.output.parent.name + "/" + args.output.name
            temp = args.output.with_suffix(".stock.tmp")
            with zipfile.ZipFile(args.template_dir / "android_source.zip") as src, src.open(member) as inp, temp.open("wb") as out:
                shutil.copyfileobj(inp, out)
            os.replace(temp, args.output)
        return
    if not args.platform:
        runpy.run_path(str(PRIVATE / "stage.py"))["stage"](PROJECT)
    else:
        runpy.run_path(str(PRIVATE / "sdk.py"))["install"](args.platform, args.arch, args.mode,
                                                           args.output, args.template_dir, args.simulator)


if __name__ == "__main__":
    main()
