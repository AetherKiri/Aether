"""Stage the optional private Godot guest player before a Godot export."""
import argparse
import os
from pathlib import Path
import runpy
import shutil
import sys

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "apps/godot_app"

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--template-dir", type=Path, help="versioned directory containing the installed export templates")
    parser.add_argument("--web-output", type=Path)
    parser.add_argument("--if-installed", action="store_true", help="allow a native-only developer build without Godot export templates")
    args = parser.parse_args()
    private = ROOT / "packages/AetherInternal/src/godot_guest/stage.py"
    if not private.is_file() or os.environ.get("AETHERKIRI_ENABLE_INTERNAL", "ON").upper() in ("OFF", "FALSE", "0"):
        # Drop generated assets when reusing a workspace for a public-only build.
        shutil.rmtree(PROJECT / "godot_guest_runtime", ignore_errors=True)
        if args.web_output:
            shutil.rmtree(args.web_output / "godot_guest", ignore_errors=True)
        return
    if sys.platform == "darwin":
        data = Path.home() / "Library/Application Support/Godot"
    elif sys.platform == "win32":
        data = Path(os.environ["APPDATA"]) / "Godot"
    else:
        data = Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "godot"
    template_dir = args.template_dir or Path(os.environ.get("GODOT_TEMPLATE_DIR", data / "export_templates/4.7.2.stable"))
    template = template_dir / "web_nothreads_release.zip"
    if not template.is_file():
        if args.if_installed:
            print(f"Godot guest player was not staged. Install {template} for the launcher.")
            return
        sys.exit(f"Install the Godot 4.7.2 single-thread Web export template at {template}")
    runpy.run_path(str(private))["stage"](PROJECT, template, args.web_output)

if __name__ == "__main__":
    main()
