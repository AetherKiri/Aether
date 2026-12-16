# AetherKiri Development Guide

[English](development.md) | [简体中文](development.zh-CN.md)

This document is the main engineering reference for AetherKiri. It covers the
current Godot integration, repository layout, important files, build
flows, test flows, probe configuration, platform notes, and debugging habits.

## Current Product Shape

Aether supports multiple runtimes. The KiriKiri2 path in the Godot app is
one example:

```text
Godot App Shell
  -> Godot 4.6 GDExtension Host
    -> C ABI Engine Bridge
      -> C++ Engine Core
        -> KiriKiri Runtime / Plugins
```

The Godot app in `apps/godot_app` can also use the [native host](../bridge/native_host/README.md)
for supported sessions. The [migration plan](https://github.com/AetherKiri/Aether/issues/596)
tracks the transition to a Flutter shell by runtime and platform.

## Rendering Architecture

The app exposes three renderer choices in the Godot settings UI:

| Backend | Role | Production target |
| --- | --- | --- |
| Godot Native | Default Godot-owned GPU rendering path. Textures and render resources are owned by Godot and displayed directly by the Godot UI. | Yes |
| GPU Bridge | Compatibility/performance bridge for external native GPU render targets imported into Godot. | Yes, as explicit fallback/comparison |
| Debug CPU | RGBA readback/upload fallback. Useful for debugging correctness when GPU paths are suspect. | No |

CPU upload must remain a debug fallback. Performance work should target Godot
Native first, then GPU Bridge where native coverage is incomplete.

### Final-frame scaling

The scaling selector also offers **MetalFX Spatial** on macOS/iOS. It scales the
final 2D game texture to the displayed pixel area, independently of the output
resolution and enhancement chain. It requires the native Metal driver, a
supported GPU, macOS 13/iOS 16 or newer, and the optional frame-effect provider.
Use Godot's default rendering thread mode; its experimental separate rendering
thread currently uses the fallback.
Unavailable devices, processing errors and downscaling use Bicubic. The setting
is preserved across launches; choosing it does not change game input coordinates.

Run `tests/frame_upscale_settings_test.gd` with Godot's `--script` option from
`apps/godot_app` to check settings and display sizing. Run
`tests/frame_upscale_test.gd` with `--rendering-method mobile --rendering-driver metal`
to exercise native output, animation, resize and resource release. Set
`AETHER_TEST_REQUIRE_UPSCALER=1` to fail instead of skipping the native cases on an
unsupported renderer. A headless run checks the source-texture fallback.

## Repository Layout

| Path | Purpose |
| --- | --- |
| `apps/godot_app/` | Godot project, scene, scripts, assets, export presets, and GDExtension descriptor. |
| `bridge/godot_extension/` | C++ GDExtension classes exposed to Godot, including the host node/player binding. |
| `abi/` | Stable C ABI between the Godot host and the engine core. Keep this narrow and versionable. |
| `packages/AetherKrkr/` | KiriKiri engine runtime submodule: script VM, storage, events, window/layer system, rendering, audio, movie, and plugin infrastructure (`core/`, `plugins/`, `external/`). |
| `bridge/krkr2_runtime/` | KiriKiri integration glue: the legacy engine_api implementation, host hooks, and the krkr2core/krkr2plugin linkage. |
| `build/` | Platform build entry scripts and validation scripts. |
| `tests/` | Unit tests, fixtures, and generic probe profiles. Committed test profiles must not contain local absolute game paths. |
| `tools/` | Developer tools such as XP3 helpers and plugin audit utilities. |
| `vcpkg/` | Local vcpkg ports and triplets used by this project. |
| `.devtools/vcpkg/` | Optional local vcpkg checkout. This directory is ignored and can be recreated. |
| `doc/` | Engineering documentation. Start here for development notes. |

## Important Files

| File | Purpose |
| --- | --- |
| `build.sh` | Unified build entry point. Dispatches to platform scripts in `build/`. |
| `scripts/build_macos.sh` | Builds C++ core/GDExtension for macOS, stages dylibs, exports the Godot macOS app. |
| `scripts/build_ios.sh` | Builds iOS device or simulator static libraries, exports and patches the Xcode project. |
| `scripts/build_android.sh` | Builds Android native libraries and exports APKs through Godot. |
| `scripts/build_web.sh` | Builds the Emscripten Web GDExtension side module and exports the Godot Web app when dlink templates are installed. |
| `CMakeLists.txt` | Top-level native build. Adds engine API, GDExtension, core, plugins, tests, and tools. |
| `CMakePresets.json` | Named CMake presets for macOS, iOS, Android, Web, and related build directories. |
| `vcpkg.json` | Native dependency manifest. Godot Native must not depend on ANGLE. |
| `apps/godot_app/project.godot` | Godot project settings and input/export defaults. Do not commit local game paths here. |
| `apps/godot_app/export_presets.cfg` | Godot export presets for macOS, iOS, Android, and Web. Signing-sensitive values may need local overrides. |
| `apps/godot_app/aether_kiri.gdextension` | GDExtension library map for debug/release and target platforms. |
| `apps/godot_app/scenes/main.tscn` | Main scene. Most UI is currently built by script. |
| `apps/godot_app/scripts/main.gd` | Main app shell and integration point: home/settings/game UI, renderer selection, input forwarding, and diagnostic snapshot providers. |
| `apps/godot_app/scripts/diagnostic_session.gd` | Bounded structured events, marker windows, public Documents storage, snapshots, and ZIP export. |
| `apps/godot_app/scripts/debug_console.gd` | Session-only in-app Overview/Events/Logs/Input/Plugins drawer and diagnostic actions. |
| `doc/diagnostics.md` | Maintainer workflow for in-app inspection, host collection, bundle layout, and artifact investigation. |
| `apps/godot_app/scripts/probe_config.gd` | Shared probe/test config loader. Reads `AETHERKIRI_TEST_CONFIG` and environment overrides. |
| `apps/godot_app/scripts/smoke_test.gd` | Basic engine startup smoke probe. |
| `apps/godot_app/scripts/step_render_probe.gd` | Click/step render probe that saves screenshots after configured actions. |
| `apps/godot_app/scripts/perf_input_probe.gd` | Input latency/performance probe around click/text behavior. |
| `apps/godot_app/scripts/sequence_perf_probe.gd` | Longer sequence FPS probe. |
| `apps/godot_app/scripts/gui_render_probe.gd` | GUI render screenshot probe. |
| `apps/godot_app/scripts/gpu_blend_self_test.gd` | Godot GPU blend self-test harness. |
| `bridge/godot_extension/src/aether_runtime_player.cpp` | Godot-visible `AetherRuntimePlayer` implementation and Godot method bindings. |
| `abi/include/engine_api.h` | C ABI exported by the engine bridge. |
| `abi/include/engine_runtime_provider.h` | Versioned runtime-provider ABI behind `AetherRuntimePlayer`. New engines implement this contract instead of another Godot Player. |
| `abi/include/engine_options.h` | Engine option keys/values shared with host code. |
| `abi/include/engine_gpu_bridge.h` | Shared GPU bridge ABI (callback tables, blend modes, `tTVPRect`/`tTVPPointD` geometry) consumed by the Godot extension and every engine runtime without krkr2 header paths. |
| `abi/src/engine_api_dispatch.cpp` | C ABI dispatch: creates, opens, ticks, renders, receives input, and routes between the legacy backend and registered runtime providers. |
| `bridge/krkr2_runtime/src/krkr2_legacy_engine_api.cpp` | Legacy KiriKiri (krkr2core) implementation of the engine ABI, linked into `engine_api` through the runtime glue. |
| `bridge/krkr2_runtime/src/krkr2_host_hooks.cpp` | Host services (audio session, texture recycle) the dispatch layer borrows from the KiriKiri runtime. |
| `abi/src/engine_api_stub.cpp` | Standalone stub of the legacy engine surface used when no KiriKiri runtime is linked (unit tests, provider-only configs). |
| `bridge/onscripter_runtime/src/onscripter_runtime_provider.cpp` | ONScripterYuri adapter for the shared runtime-provider ABI. |
| `bridge/siglus_runtime/src/siglus_runtime_provider.cpp` | SiglusEngine (siglus_rs) adapter for the shared runtime-provider ABI. |
| `bridge/siglus_runtime/cmake/PrepareSiglusRsWorkspace.cmake` | Build-time overlay: copies pristine `packages/AetherSiglus` into the build tree and applies `bridge/siglus_runtime/overlay/` patches there, keeping the submodule untouched. |
| `packages/AetherKrkr/core/environ/EngineLoop.*` | Main runtime lifecycle, tick loop, and host input conversion into TVP events. |
| `packages/AetherKrkr/core/visual/LayerManager.*` | Layer hit testing, focus/capture, mouse/touch/key dispatch, and compatibility input behavior. |
| `packages/AetherKrkr/core/visual/impl/DrawDevice.*` | Draw device bridge between window/layer updates and render managers. |
| `packages/AetherKrkr/core/visual/impl/LayerBitmapImpl.*` | Bitmap/layer pixel operations and text drawing. |
| `packages/AetherKrkr/core/visual/godot/` | Godot Native render manager and texture/backend code, when present in the branch. |
| `packages/AetherKrkr/core/plugin/PluginImpl.cpp` | Plugin registration/loading path for internal KiriKiri plugin modules. |
| `packages/AetherKrkr/plugins/CMakeLists.txt` | Plugin build wiring (krkr2 repository). Use this when adding or enabling plugin modules. |
| `tests/profiles/kr37s.json` | Generic probe profile. It intentionally has an empty `game_path`; use environment variables for local paths. |
| `doc/krkr2_plugins.md` | Reference list of known KiriKiri2 plugin names and source locations. |

## Build Prerequisites

Required for normal development:

- macOS with Xcode command line tools for macOS/iOS builds.
- CMake 3.28+ and Ninja.
- Godot 4.7 stable at `/Applications/Godot.app`, or set `GODOT_BIN`.
- Godot export templates for the platforms you build.
- vcpkg in `.devtools/vcpkg` or `VCPKG_ROOT`.

Android also needs:

- Android SDK and NDK.
- `ANDROID_HOME` or `ANDROID_SDK_ROOT`, otherwise the scripts try
  `$HOME/Library/Android/sdk`.

Web also needs:

- Emscripten/emsdk with `emcc`, `em++`, and `emar` on `PATH`.
- Godot Web GDExtension/dlink export templates installed under the Godot export
  template directory as `web_dlink_debug.zip` and
  `web_dlink_release.zip`.
- Node.js and npm for the TypeScript/Vite local Web server.

Useful environment variables:

| Variable | Purpose |
| --- | --- |
| `GODOT_BIN` | Override Godot executable path. |
| `GODOT_EXPORT_TEMPLATE` | Override a platform export template zip. |
| `GODOT_TEMPLATE_DIR` | Override the Godot export template directory, useful for Web dlink templates. |
| `VCPKG_ROOT` | Override vcpkg checkout. |
| `EMSDK` / `EMSCRIPTEN_ROOT` | Emscripten SDK/toolchain location for Web builds. |
| `AETHERKIRI_GAME_ROOT` / `AETHERKIRI_GAME_ROOTS` | Vite-only local Web game roots for read-only RangeFS testing. |
| `AETHERKIRI_WEB_AUTO_START` | Vite-only local Web switch to mount and start the configured game automatically. |
| `AETHERKIRI_ENABLE_AUTO_START` | Native desktop automation opt-in. Without it, stale `AETHERKIRI_AUTO_START_GAME` or `AETHERKIRI_AUTO_OPEN` values are ignored by normal debug/release apps. |
| `JOBS` | Override the automatic native build job count with a positive integer. |
| `IOS_SIMULATOR_ARCH` | `arm64` or `x86_64` simulator build selection. |
| `AETHERKIRI_TEST_CONFIG` | JSON probe profile path. |
| `AETHERKIRI_SMOKE_GAME` | Local game path for probes; do not commit this into profiles. |
| `AETHERKIRI_RENDER_BACKEND` | Probe backend override. |
| `AETHERKIRI_DIAGNOSTICS` | Enables runtime diagnostics in release builds without showing the desktop UI log panel. |
| `AETHERKIRI_UI_LOG` | Enables the desktop loading/runtime UI log panel. Keep it off in user-facing release builds unless diagnosing a problem. |
| `AETHERKIRI_INPUT_TRACE` | Enables engine/layer input traces. |
| `AETHERKIRI_PERF_LOG_INTERVAL` | Performance log interval in seconds. |
| `AETHERKIRI_FRAME_SPIKE_MS` | Logs frames slower than this threshold. |
| `AETHERKIRI_VERBOSE_RENDER_LOG` | Enables verbose render logging in the Godot shell. |
| `AETHERKIRI_LIVE_FPS_LOG` | Writes runtime FPS/performance diagnostics to the given file path. |
| `AETHERKIRI_IOS_DIAGNOSTICS` | iOS convenience switch for device diagnostics; use it with `devicectl --console`. |
| `AETHERKIRI_IOS_FILE_LOG` | With `AETHERKIRI_IOS_DIAGNOSTICS`, writes `user://aetherkiri-ios-live.log` when no explicit `AETHERKIRI_LIVE_FPS_LOG` is set. |

The default uses the build host’s available logical CPUs, not the target
architecture. When memory is known, it allows roughly one job per 2 GiB
(minimum one job). Linux uses available RAM and visible cgroup v2 CPU and
memory limits; macOS budgets from physical RAM minus 2 GiB for the host,
not live memory pressure. On Windows the detector works in Git Bash/MSYS2
and Cygwin; WSL uses the Linux path. This does not add a Windows build target.
Use `./build.sh … --jobs=4` or `JOBS=4` for a lower limit if the machine is
short of memory. `--jobs=N` takes precedence over `JOBS`; both bypass detection.

## Build Commands

Use `./build.sh <platform> <debug|release>`.

```bash
./build.sh macos debug
./build.sh macos release
./build.sh ios debug --simulator
./build.sh ios debug --simulator --simulator-arch=arm64
./build.sh ios release
./build.sh android debug --abi=arm64-v8a
./build.sh android release --abi=arm64-v8a
./build.sh web debug
./build.sh web release
```

Clean a platform build:

```bash
./build.sh --clean macos release
```

## Platform Build And Launch

Windows x64 Debug from source in an x64 Visual Studio Developer PowerShell with CMake, Ninja, vcpkg and Godot 4.7.2 installed. Initialize the public build dependencies described in the [README](../README.md#build) first. The QLIE step requires access to the private AetherELIQ package.

```powershell
git submodule update --init packages/AetherELIQ
cmake --preset "Windows Debug Config" -DAETHERKIRI_ENABLE_QLIE=ON
cmake --build --preset "Windows Debug Build" --target aether_kiri_godot
& "C:/path/to/Godot_v4.7.2-stable_win64_console.exe" --path apps/godot_app --rendering-method gl_compatibility
```

Import the game folder from the library UI. For a QLIE pack with a custom entry, set **QLIE startup script** in the game details to the path inside the archive. [Start-AetherUI.ps1](../scripts/Start-AetherUI.ps1) is a WHITE ALBUM2 launcher.

macOS debug:

```bash
./build.sh macos debug
out/godot/macos/debug/AetherKiri.app/Contents/MacOS/AetherKiri
```

macOS release:

```bash
./build.sh macos release
open -n out/godot/macos/release/AetherKiri.app
```

iOS Simulator:

```bash
./build.sh ios debug --simulator --simulator-arch=arm64
xcodebuild \
  -project out/godot/ios-simulator/debug/AetherKiri.xcodeproj \
  -scheme AetherKiri \
  -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M4)' \
  build
```

iOS device:

```bash
./build.sh ios release
xcodebuild \
  -project out/godot/ios/release/AetherKiri.xcodeproj \
  -scheme AetherKiri \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  CODE_SIGN_IDENTITY='Apple Development' \
  build
xcrun devicectl device install app \
  --device <device-identifier> \
  /path/to/AetherKiri.app
```

Android debug:

```bash
./build.sh android debug --abi=arm64-v8a
adb install -r out/godot/android/debug/Aether-debug.apk
adb shell monkey -p org.github.krkr2.aetherkiri \
  -c android.intent.category.LAUNCHER 1
```

Android release:

```bash
./build.sh android release --abi=arm64-v8a
```

The release APK is unsigned unless a release keystore is configured.

Web debug:

```bash
source /path/to/emsdk/emsdk_env.sh
./build.sh web debug
npm install
npm run web:dev:debug
```

Web release:

```bash
source /path/to/emsdk/emsdk_env.sh
npm install
npm run web:build:release
npm run web:dev:release
```

The native side module is written to
`apps/godot_app/bin/web/<debug|release>/aether_kiri_godot.wasm`. The complete
Godot Web export is written to `out/godot/web/<debug|release>/`, with
`index.html` as the browser entry point. Upload the contents of
`out/godot/web/release/` to static hosting or a CDN for production.

Web exports are built for threaded, SIMD-enabled WebAssembly. They need
cross-origin isolation headers when served in a browser, which the
TypeScript/Vite dev server provides for local testing. Production servers must
send these headers on the app shell, JavaScript, wasm, pck, and asset files:

```text
Cross-Origin-Opener-Policy: same-origin
Cross-Origin-Embedder-Policy: require-corp
Cross-Origin-Resource-Policy: same-origin
```

Also configure `application/wasm` for `.wasm` files and
`application/octet-stream` for `.pck` files. Web currently uses Emscripten's
virtual filesystem through a conservative platform shim in
`packages/AetherKrkr/core/environ/web/Platform.cpp`. Cloud Web deployments cannot read user game
files from server environment variables; the product import path is the browser
file/directory picker. After user authorization, local `File`/`Blob` objects are
mounted read-only under `/webgames/<id>` with Range reads, so multi-GB packages
do not pass through `copyToFS` or MEMFS. Saves, game configuration, and other
runtime writes are persisted under the current site's IndexedDB-backed
`/userfs`.

For automated local testing only, run
`AETHERKIRI_GAME_ROOT=/absolute/path AETHERKIRI_WEB_AUTO_START=1 npm run web:dev:release`.
Use `AETHERKIRI_WEB_AUTO_START_INDEX` or `AETHERKIRI_WEB_AUTO_START_NAME` when
multiple roots are configured. These are only Vite local-development shortcuts.

GitHub Actions Web builds restore `web-vcpkg-bundle` when it exists. Run the
manual `Web Vcpkg Bundle` workflow after changing Web vcpkg ports, triplets, or
dependency versions; otherwise the first Web Build must compile the full
wasm32-emscripten dependency set and can take tens of minutes. The Web Build
workflow also saves vcpkg, emsdk, and ccache state on failure so reruns do not
throw away a completed dependency build.

On iOS/iPadOS, copy games through the Files app into:

```text
On My iPad/iPhone -> AetherKiri -> Games
```

Return to AetherKiri and tap refresh.

## Runtime UI Flow

The Godot shell mirrors the old mobile app flow:

1. Home page scans known games.
2. On iOS/iPadOS, users copy games through Files and tap refresh.
3. On platforms with file-system access, the primary action can import/select a
   directory or package.
4. Game detail page shows path, play time, scrape/cover actions, rename/remove,
   and launch.
5. Launch switches to a full-page loading console. New log lines should
   auto-scroll to the bottom.
6. After startup succeeds, the shell hides and the game viewport fills the app.
7. Settings persist renderer, performance overlay, frame limit, orientation,
   and developer toggles.

## Runtime Architecture

Godot owns exactly one native-facing class. Runtime implementations do not
register their own Godot Nodes or duplicate texture, enhancement, media,
diagnostic, StoreKit, and platform-file-picker behavior:

```text
Godot
  └── AetherRuntimePlayer
        └── engine API dispatcher
              ├── KiriRuntime ───── KiriKiri
              ├── OnsRuntime ────── ONScripterYuri
              └── A Runtime
```
`AetherRuntimePlayer` is the stable host facade. KiriRuntime is the existing
legacy engine API backend; OnsRuntime and A Runtime implement the
versioned `engine_runtime_provider_v1_t` ABI. A new visual-novel engine belongs
behind that ABI and must not introduce another `Aether*Player` Godot class.
SiglusEngine games route through the same dispatcher via the `siglus` runtime
provider (`bridge/siglus_runtime`), which wraps the Rust FFI host built from
the `packages/AetherSiglus` submodule.
The dispatcher owns probing and lifecycle selection, while the Player owns all
Godot-specific presentation and platform services.

## Input Pipeline

Godot events are handled in `apps/godot_app/scripts/main.gd` and forwarded to
`AetherRuntimePlayer`, then through the engine API dispatcher into the selected
runtime. KiriRuntime converts them through `EngineLoop` into TVP events;
provider runtimes translate the same stable input ABI into their native event
systems.

Important rules:

- Desktop mouse events may trigger a small forced tick to keep click/text reveal
  responsive.
- Mobile touch events must not also forward Godot's emulated mouse events.
  Otherwise one tap can become two KiriKiri clicks.
- Mobile touch should rely on the normal frame loop instead of extra forced
  ticks unless there is a measured reason.
- Save/load/gallery compatibility Enter fallbacks belong in
  `LayerManager.cpp`, and should only target visible, enabled selection layers.

## Test Profiles And Probes

Committed profiles live in `tests/profiles/`. They must be portable and must
not contain machine-local absolute paths. Use environment variables for local
games:

```bash
AETHERKIRI_TEST_CONFIG="$PWD/tests/profiles/kr37s.json" \
AETHERKIRI_SMOKE_GAME="/path/to/game" \
/Applications/Godot.app/Contents/MacOS/Godot \
  --path apps/godot_app \
  --script res://scripts/smoke_test.gd
```

Step render probe:

```bash
AETHERKIRI_TEST_CONFIG="$PWD/tests/profiles/kr37s.json" \
AETHERKIRI_SMOKE_GAME="/path/to/game" \
/Applications/Godot.app/Contents/MacOS/Godot \
  --path apps/godot_app \
  --script res://scripts/step_render_probe.gd
```

Input/performance probe:

```bash
AETHERKIRI_TEST_CONFIG="$PWD/tests/profiles/kr37s.json" \
AETHERKIRI_SMOKE_GAME="/path/to/game" \
out/godot/macos/debug/AetherKiri.app/Contents/MacOS/AetherKiri \
  --script res://scripts/perf_input_probe.gd
```

Common profile fields:

| Field | Purpose |
| --- | --- |
| `game_path` | Optional portable game path. Prefer empty in committed profiles. |
| `backend` | Renderer name, usually `Godot Native`. |
| `surface_size` | Engine render size, for example `[1280, 720]`. |
| `window_size` | Probe window size. |
| `coord_size` | Coordinate space used by clicks. |
| `startup_timeout_frames` | Startup wait limit. |
| `warmup_frames` | Frames to wait after startup before measuring. |
| `after_click_frames` | Default wait after each configured click. |
| `measure_frames` | FPS measurement window. |
| `clicks` | Ordered click steps with `x`, `y`, optional `name`, and optional `after_frames`. |
| `perf_input` | Extra click/frame settings for input latency probes. |

## Validation Checklist

Before pushing engine/render/input work, run the narrowest checks that cover the
change:

```bash
/Applications/Godot.app/Contents/MacOS/Godot \
  --headless \
  --path apps/godot_app \
  --check-only \
  --quit
```

Build checks:

```bash
./build.sh macos debug
./build.sh macos release
./build.sh ios debug --simulator
./build.sh ios release
./build.sh android debug --abi=arm64-v8a
./build.sh web debug
```

Renderer migration checks:

```bash
rg "F[l]utter|f[l]utter|A[N]GLE|Platform[ ]Graphics" \
  README.md README.zh-CN.md apps bridge scripts CMakeLists.txt
rg "u[n]official-angle|l[i]bEGL|l[i]bGLESv2" \
  CMakeLists.txt bridge cpp scripts vcpkg.json
```

Manual game smoke:

- Open a game.
- Reach the title page.
- Start or load a save.
- Verify mouse/touch input.
- Verify text reveal and click-to-complete text behavior.
- Open menu.
- Verify audio.
- Save once.
- Exit back to shell.
- Check FPS and frame spike logs.

When a game has been manually smoke-tested or flow-tested, update
`doc/verified_games.md` before committing the validation work. Record the exact
game title, platform/build, import path, verified scope, result, and the
verifier's GitHub handle or profile link. Do not record machine-local game
paths in the verified-games list. Keep the localized
`doc/verified_games.zh-CN.md` list in sync when updating public compatibility
notes.

## Debugging Notes

For hard-to-describe performance, input, rendering, or native failures, start with a [unified diagnostic session](diagnostics.md):

```bash
python3 tools/diagnose.py run android
```

Reproduce the symptom, tap **标记问题** in the app, and press Enter in the terminal. The tool creates a ZIP containing structured events, platform evidence, and a bounded summary. The individual environment variables below remain available for narrow experiments, but no longer need to be assembled manually for routine captures.

Release builds do not continuously drain runtime logs or update the UI log panel
by default. This keeps normal user builds from paying the per-frame logging/UI
cost. Enable only the diagnostics you need:

```bash
AETHERKIRI_DIAGNOSTICS=1 ...
AETHERKIRI_UI_LOG=1 ...
AETHERKIRI_INPUT_TRACE=1 ...
AETHERKIRI_FRAME_SPIKE_MS=20 ...
AETHERKIRI_VERBOSE_RENDER_LOG=1 ...
AETHERKIRI_LIVE_FPS_LOG=/tmp/aetherkiri-live.log ...
```

Native desktop builds intentionally ignore `AETHERKIRI_AUTO_START_GAME` and
`AETHERKIRI_AUTO_OPEN` unless automation is explicitly enabled. This prevents a
normal debug/release app launched from Finder from inheriting stale global
`launchctl` debug variables and jumping straight into the previous game. For
native automation runs, opt in explicitly:

```bash
AETHERKIRI_ENABLE_AUTO_START=1 \
AETHERKIRI_AUTO_START_GAME=/path/to/game \
out/godot/macos/debug/AetherKiri.app/Contents/MacOS/AetherKiri
```

For macOS release logging, run the app binary directly so it inherits the shell
environment:

```bash
AETHERKIRI_DIAGNOSTICS=1 \
AETHERKIRI_UI_LOG=1 \
AETHERKIRI_FRAME_SPIKE_MS=20 \
out/godot/macos/release/AetherKiri.app/Contents/MacOS/AetherKiri
```

On iOS device:

```bash
xcrun devicectl device process launch \
  --device <device-identifier> \
  --terminate-existing \
  --console \
  --environment-variables '{"AETHERKIRI_IOS_DIAGNOSTICS":"1","AETHERKIRI_INPUT_TRACE":"1","AETHERKIRI_FRAME_SPIKE_MS":"20"}' \
  com.liuyu.aetherkiri.kr37s
```

The desktop UI log panel is not shown on mobile. Use `--console` or device
syslog/crash logs for iOS release diagnostics. Use `--console` only when
actively collecting logs, because it waits for the process and can keep a
terminal session occupied.

### Compiled TJS2 analysis

`packages/tjs2Decompiler` is an optional developer-only Rust helper. It is a
git submodule and is deliberately not part of any application or native runtime
target. Initialize and build it with:

```bash
git submodule update --init packages/tjs2Decompiler
cargo build --release --manifest-path packages/tjs2Decompiler/Cargo.toml
```

The resulting `packages/tjs2Decompiler/target/release/tjs2dec` accepts a
structured `TJS2100` bytecode file. Useful views are:

```bash
packages/tjs2Decompiler/target/release/tjs2dec disasm /path/to/script.tjs
packages/tjs2Decompiler/target/release/tjs2dec ssa /path/to/script.tjs
packages/tjs2Decompiler/target/release/tjs2dec ssa --hlir /path/to/script.tjs
packages/tjs2Decompiler/target/release/tjs2dec tjs /path/to/script.tjs
packages/tjs2Decompiler/target/release/tjs2dec emit-tjs /path/to/script.tjs
```

Treat decompiler output as analysis evidence, not as authoritative source.
Before implementing a compatibility plugin, cross-check class/object counts,
call flow, constants, and native method boundaries against the engine's own
bytecode dump and the original plugin's native disassembly. Do not commit game
scripts, extracted bytecode, DLLs, or machine-local paths.

## Code Change Guidelines

- Keep engine behavior independent of the app shell. Follow the
  [runtime development workflow](../.agents/skills/runtime-development/SKILL.md) for new engines and
  original-engine comparisons.
- Keep local test paths out of committed project settings and profiles.
- Prefer backend-specific fixes over broad behavior changes in the engine core.
- Do not silently downgrade performance paths to Debug CPU.
- Treat `abi` as a stable boundary.
- Add plugin compatibility only when behavior is real or intentionally
  documented; avoid pretending unsupported APIs succeeded.
- Preserve user work in the working tree. Do not reset or revert unrelated
  files.
