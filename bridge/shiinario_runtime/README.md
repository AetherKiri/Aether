# ShiinaRio / OpenShiina Runtime

Aether recognizes ShiinaRio (椎名里緒) games by a `WARC 1.0`–`1.7` `.war` archive alongside `RIO.INI` (or any `*.ini` whose first non-empty, non-comment line begins with `[椎名里緒` in Shift-JIS/UTF-8 or `[rio shiina` case-insensitively) and registers the `shiinario` Provider v1 runtime.

The [AetherShiinaRio submodule](../../packages/AetherShiinaRio) supplies the OpenShiina C++20 interpreter, archive decryption schemes, pixel compositors, audio mixer, and format/opcode tables (`src/OpenShiina.Core/Data/`). At build time `embed_data.py` packs `Formats.Json` and `ScnOps/*.tsv` into a compressed embedded table that is materialized on demand into the session cache directory so desktop, Android, and iOS builds share the same zero-setup packaging.

Text rendering uses FreeType callbacks backed by Aether's `default_font` option (`aetherkiri-runtime-cjk.otf`), platform CJK fallbacks when available, in-memory fonts registered by game scripts, and translation gaiji mappings. Audio output uses SDL2 float32 stereo mixing at 44,100 Hz and gracefully falls back to silent headless mode if no audio device is available.

## Supported options

- `default_font`: path to a fallback CJK font file for FreeType rendering.
- `shiinario.data_dir`: override directory containing `Formats.Json` and `ScnOps/`.
- `shiinario.translation`: `""` (game's own `translation/` folder), `"none"`, or a path.
- `shiinario.code_page`: `"932"` (Shift-JIS), `"950"` (Big5), or `"936"` (GBK).
- `shiinario.save_dir`: override root directory for game saves (defaults to `<writable_path>/shiinario`, or `<game_root>/.aether-saves/shiinario` when no writable path is supplied).
- `shiinario.test`: `"1"` enables deterministic test mode before the first frame.

## Standalone probe

Build and run the standalone probe without a Godot or Flutter SDK:

```sh
cmake -S . -B out/native-host -G Ninja \
  -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_SHIINARIO=ON \
  -DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_GODOT_EXTENSION=OFF \
  -DBUILD_NATIVE_HOST=ON
cmake --build out/native-host --target shiinario-native-probe
out/native-host/bridge/native_host/shiinario-native-probe
```

Pass `<game-root> <font-path> <output-dir>` to exercise real-game startup, frame capture, pause/resume, input, and teardown.
