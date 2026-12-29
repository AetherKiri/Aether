#!/usr/bin/env python3
"""Keep Godot's checked-in res:// imports usable without symlinks or a build step."""
import argparse
from filecmp import cmp
from pathlib import Path
import shutil

ROOT = Path(__file__).resolve().parents[1]
ASSETS = ROOT / "apps/shared_assets/lib"
GODOT = ROOT / "apps/godot_app/assets"


def sync(check=False):
    if not check and not GODOT.is_dir():
        return  # A standalone checkout only needs the shared output.
    if not ASSETS.is_dir() or not GODOT.is_dir():
        raise SystemExit("Sync requires both the shared assets and the Godot project")
    stale = []
    for source in sorted(ASSETS.rglob("*")):
        if not source.is_file() or source.name.startswith("."):
            continue
        target = GODOT / source.relative_to(ASSETS)
        if target.is_file() and cmp(source, target, shallow=False):
            continue
        if check:
            stale.append(str(target.relative_to(ROOT)))
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
    if stale:
        raise SystemExit("Run python3 tools/sync_shared_assets.py to refresh\n" + "\n".join(stale))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    sync(parser.parse_args().check)
