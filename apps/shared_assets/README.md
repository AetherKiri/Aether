# Shared app assets

Edit fonts, icons and theme data under `lib/`. The local Flutter package exposes these files as `packages/aether_assets/...`. List only the resources the shell needs in [the Flutter manifest](../flutter_app/pubspec.yaml). Relative paths that escape the Flutter project can put files outside the APK's asset bundle.

Godot imports resources inside its project. The checked-in copies under `apps/godot_app/assets` preserve the existing `res://assets/` paths, UIDs and import settings. This lets the editor, direct exports and native tests use the files on a fresh checkout without requiring symlink support. Run `python3 tools/sync_shared_assets.py` from the repository root after editing a source file. Commit the corresponding Godot copies and any new Godot import settings. Use `--check` to verify the files without writing them.

[App icon generation](../godot_app/assets/icons/astryx/README.md) and the [Astryx preview](../../tools/astryx-preview/README.md) commands refresh the Godot copies automatically in a full checkout. Keep asset licenses alongside the sources and include third-party notices in `LICENSE` for Flutter's license registry.
