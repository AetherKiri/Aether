# Experimental embedded rfvp provider

This is a native provider for FVP HCB games, using the pinned
`packages/rfvp` submodule. It implements `engine_runtime_provider_v1_t`; Godot
presents the native-resolution frame and owns the window and input coordinates.
The default `auto` renderer sends RFVP's scene traversal through AetherKiri's
Godot GPU Bridge when RenderingDevice is available, with a software fallback.
It does not launch the Windows executable or the standalone rfvp application.

## Build

Initialize `packages/rfvp` and install Rust/Cargo with a target matching the C++
build. Direct CMake builds opt in with `-DAETHERKIRI_ENABLE_RFVP=ON`. Web is
unsupported. Build iOS and macOS one architecture at a time. Linux needs ALSA
development libraries for native audio.

Android CI includes RFVP in both arm64-v8a APKs. For a local Android build,
follow the normal SDK and NDK setup, then run

```sh
git submodule update --init packages/rfvp
rustup target add aarch64-linux-android
./build.sh android release
```

The Android script enables RFVP when its sources are present. Set
`AETHERKIRI_RFVP_DIR` to use another checkout, or `AETHERKIRI_ENABLE_RFVP=OFF`
to omit it. The C++ provider lives in `libaether_kiri_godot.so`. Its Rust core
lives in `libaether_rfvp_android.so`, which exports only the `aether_rfvp_*`
C API. This keeps CPAL's bundled Oboe separate from the host's Oboe. The
versions can have incompatible C++ object layouts despite matching symbol
names. The export step checks for both the provider and its core before
replacing the previous APK. The Godot host supplies the Java VM and a global
Application reference before CPAL opens its audio stream. The first RFVP
launch retains a loader reference for the life of the process because the
audio worker can finish after Godot unloads its extension.

To run the standalone provider tests on a desktop host:

```sh
cmake -S bridge/rfvp_runtime -B out/rfvp-check -G Ninja -DCMAKE_BUILD_TYPE=Debug
cmake --build out/rfvp-check
ctest --test-dir out/rfvp-check --output-on-failure
```

For a standalone Android build, run `ctest -R rfvp-android-elf-exports` in
the build directory on the host to check the core's dynamic symbols. Run
`rfvp-decoder-link-test` and `rfvp-android-context-test` on the device with
`adb shell`, placing the matching C++ runtime and `libaether_rfvp_android.so`
on `LD_LIBRARY_PATH`. The context test checks that opening a game without
a Java VM fails cleanly. Test playback and shutdown through the Android app,
which owns the Java VM and Application reference.

`RFVP_CARGO` and `RFVP_RUSTC` select the toolchain. Android builds use
`aarch64-linux-android` for arm64-v8a.
Cargo uses the committed bridge lockfile with `--locked`. This lockfile covers
the small generated workspace, not all upstream console and tool packages.

## Resources and behavior

- Import an extracted game directory containing a valid `.hcb` and its original
  resource packs/subdirectories. The library selects the HCB launch entry.
  Direct HCB selection also works; explicitly select one if several exist.
- Original Japanese scripts default to Shift-JIS. The game's detail page offers
  a persistent script-encoding choice (Shift-JIS, GBK, Big5, CP949 or UTF-8). Choose the
  encoding of the actual HCB, not the desired display language. The developer
  override `AETHERKIRI_RFVP_ENCODING` remains available. Metadata refresh preserves
  manually selected launch files, including the empty auto-detect choice.
  Translation patches must be prepared as a separate raw HCB first; renaming a
  compressed `.pck` to `.hcb` does not convert it. Windows patch DLLs are not run.
- One rfvp session may be open per process, because upstream owns global state.
  Host-managed saves use the absolute game and script paths and the encoding.
  Game-local saves under `savedata/rfvp` use the relative script path and
  encoding, so the game directory can move with its saves.
- Pointer buttons, cursor, scroll, navigation/function keys and gesture cancel
  are mapped to the upstream input manager. The provider does not advertise
  text-entry/IME support. Pointer positions and deltas use the native frame
  size, independently of the shell's requested presentation surface.
- The selected backends include audio and native WMV/MPEG movies, not MP4.
  Pause freezes host ticks and pauses audio; resume offsets the movie clock.
  Actual audio/video synchronization still requires game-flow testing.
- Script-driven save/load uses VM/state snapshots and CPU thumbnails. Legacy
  standalone native save/load dialogs are not implemented and return an
  explicit error. Exit requests return control to the application host.
- `rfvp_renderer=auto|gpu|cpu` is a pre-open engine option. `auto` is the
  default, `gpu` requires the Godot GPU Bridge, and `cpu` is useful for visual
  comparison. The app-level developer override is
  `AETHERKIRI_RFVP_RENDERER`. Normal GPU presentation stays on-device; a
  readback occurs for host RGBA requests (save thumbnails or screenshots) and
  when a mask dissolve needs the previously presented frame. Mask dissolves
  temporarily composite the whole frame on the CPU, then resume GPU rendering;
  additive primitives use the bridge's SRCALPHA/ONE blend mode.
- New RFVS payloads use a version-2 envelope to preserve active motions, sprite
  and snow animations, and text-reveal coroutine linkage. Version-1 snapshots
  remain readable, but missing playback state in old files cannot be recovered
  retroactively. Create a new save to benefit from complete playback capture.

## Source and license boundary

`cmake/PrepareRfvpSources.cmake` creates a build-tree copy and applies the host
overlay without modifying the pinned submodule. The overlay redirects game,
save and cache roots, resets per-session globals, adds pause/cancel hooks, and
replaces the upstream embedded Microsoft fonts with AetherKiri's OFL runtime
font. Large audio channel slot buffers are heap-backed so initialization also
fits the host's smaller asynchronous-startup thread stack. Audio streams share
one pauseable mixer track, including movie audio and retiring fade-outs. The compiled rfvp
crate is a Rust static library behind a private C ABI;
no Rust layout crosses the engine-provider ABI.

The rfvp crate uses full optimization even in the development profile, retaining
debug assertions. Release builds use ThinLTO and one code-generation unit. CPU
rendering skips zero-opacity quads and rasterizes
axis-aligned quads once, avoiding redundant triangle scans and a double-blended
translucent diagonal. Rotated/sheared geometry retains the triangle path.

The rfvp sources and Rust modifications are MPL-2.0. Distributors must retain
the source notices and make the covered sources and these modifications
available under MPL-2.0. The font license is
`apps/godot_app/assets/fonts/OFL.txt`. No commercial game assets belong here.

## Verification scope

The provider test renders upstream's open-source painter, then runs an original
minimal HCB fixture for click/erase, keyboard-driven save/load, cancellation,
pause/resume, single-session isolation and reopening. Fixture bytecode is
generated by the test; there are no commercial assets in the test suite.
The save regression also commits a second slot from the prepared gameplay
snapshot, then loads it: completing a write must release its request without
discarding the pre-menu payload. Another fixture saves during a fade and checks
that the animation reaches its destination after load. Rust regressions cover
V1/V2 round trips, malformed payloads, fixed-buffer lengths, text waiters,
opacity culling, translucent diagonals, sampling/clipping/flipping parity, and
the lazy GPU texture, batching, readback and cleanup contract.
Godot's input mapping regression covers rfvp
at a mismatched presentation size while preserving KiriKiri's surface mapping.
Games open on a native worker thread, matching the application's asynchronous
startup, and then tick, handle input and close on the host thread.
Pointer events retain their order across VM ticks. Each mouse button changes
state at most once per tick, so a short tap cannot publish its press and release
edges together and bypass a slider's setting callback. Consecutive moves are
coalesced; cancellation and pause discard queued input and clear held buttons.
Host pointer regressions cover short taps, repeated clicks and cancellation.

The provider's on-demand JSON diagnostics expose the two global regions,
their boundary, and loaded text slots' speed and reveal counts. Runtime probes
can check both the script's option display and the value consumed by the text
engine, including after a save-directory seed is loaded in a fresh process.

The macOS arm64 Debug app has also been smoke-tested through the normal library
import/launch flow, presenting the painter's 1024x640 frame via Godot/Metal.
A local smoke test with the original Shift-JIS script of
`アストラエアの白き永遠 ver1.1` reached the title and opening story, advanced text,
opened the save/load menus, wrote a thumbnail-bearing slot and resumed gameplay
after loading it. A subsequent normal-library run with its prepared GBK script
verified Chinese dialogue, current-line restoration after load, multiple manual
slots, app restart, automatic text advancement and the following two-character
scene. Original resources and the original script were preserved.
This is still limited gameplay coverage, not a full playthrough or a claim about
audio synchronization, all movies, gallery modes or long-session stability.

The standalone host tests do not require commercial assets. The pinned upstream
crate also contains eight legacy tests whose external parser/save/texture samples
are absent from the checkout; those cannot be counted as passing. The remaining
self-contained upstream/host tests can run independently.

The upstream painter's canvas drawing is not used as a passing input test:
at the pinned revision it observes the click and cursor coordinates but does
not issue the expected tile update. Its title/frame alone does not prove its
application logic works.

These tests are not a full AetherKiri application or commercial-game
compatibility certification. Do not add a game to the verified-games list
until the normal application import/launch and the claimed flows are exercised
and confirmed by the user.

### Upstream upgrade validation

The pin `062fec82033b554b9eb3b5da069518c0c96a354e` advances from `a109139`
by five commits and updates the crate to 0.7.0. The first commit, despite its
"add ADRs" title, changes rendering and script
semantics: Sprt texture -1 draws the previous frame; Tile color -1 reads the
window color from volatile globals instead of palette slot 255; ColorSet checks
signed IDs; integer scales clamp to [100, 10000]; PrimSetZ and TimerSuspend
distinguish the script True tag from floats and integers.

The host overlay adapts the new previous-frame texture to the Godot GPU bridge,
with explicit ownership and readback before the next frame clears the target.
Previous-frame sprites retain upstream's software-renderer one-frame activation
delay. GPU snapshot failures must not reuse stale CPU pixels. The existing
mask-dissolve whole-frame CPU fallback and RGBA/BGRA conversion remain covered.

The subsequent PSV update adds bounded diagnostics and shared resource timing,
uses font metrics instead of rasterizing discarded glyph bitmaps, and reuses
text advances. Vita-specific texture/thumbnail changes and the new no_std-only
`config.toml` boot path are outside this host feature set. Aether keeps its
explicit script/encoding selection and isolated save roots; a game-directory
`config.toml` does not override the launcher's selection.

Only the rfvp package version changes in the Cargo manifest and embedded lock;
no dependency versions or serialized snapshot fields change. The lockfile is
checked with `--locked`; RFVS V1/V2
layout adapters and the prior graph restore semantics remain in place. The
six CTest suites retain provider, decoder coexistence, host, VM text, graph save
and timer coverage. New host regressions cover the script type/range contracts
and previous-frame rendering integration. Upstream's no_std command renderer and
standalone wgpu renderer are not selected by the embedded host feature set.

The earlier application and game smoke tests above describe previous
integrations, not a gameplay re-test of this pin. Current exact-head CI evidence
belongs in the upgrade PR; standalone tests do not certify Apple packaging,
commercial-game playback or audio/video synchronization.
