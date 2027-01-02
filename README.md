<p align="center">
  <img src="apps/godot_app/assets/icon.png" width="112" alt="Aether app icon">
</p>

<h1 align="center">Aether</h1>

<p align="center">
  A Godot-hosted, extensible multi-runtime platform for visual novels.<br>
  <a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-macos.yml"><img alt="macOS Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-macos.yml?branch=main&amp;job=Build%20macOS%20App&amp;label=macOS"></a>
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-ios.yml"><img alt="iOS Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-ios.yml?branch=main&amp;job=Build%20iOS%20App&amp;label=iOS"></a>
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-android.yml"><img alt="Android Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-android.yml?branch=main&amp;job=Build%20Android%20App&amp;label=Android"></a>
  <a href="https://github.com/AetherKiri/Aether/actions/workflows/build-linux.yml"><img alt="Linux x86_64 Build" src="https://img.shields.io/github/actions/workflow/status/AetherKiri/Aether/build-linux.yml?branch=main&amp;job=Build%20Linux%20App%20%28x86_64%29&amp;label=Linux%20x86_64"></a>
  <a href="https://github.com/AetherKiri/Aether/blob/main/LICENSE"><img alt="License" src="https://img.shields.io/github/license/AetherKiri/Aether?logo=gnu&label=license"></a>
</p>

## Overview

Aether runs multiple visual-novel engines inside one Godot 4.7 app. A
single `AetherRuntimePlayer` hosts the native runtimes behind a versioned
provider ABI, while Godot owns the product surface: UI, final-frame
presentation, input, settings, export presets, and platform packaging. The
runtime dispatcher selects the engine from each game's markers and
capabilities.

```text
Godot App Shell
  ├─ AetherFlashPlayer ─────── Ruffle (Flash)
  ├─ AetherTyranoPlayer ────── WebKit / Android WebView (TyranoScript)
  ├─ AetherRenpyNativePlayer ─ Native Ren’Py SDK (embedded view / Surface)
  └─ AetherRuntimePlayer
       └─ Runtime Dispatcher
            ├─ KiriRuntime ──────── KiriKiri2 core / plugins
            ├─ OnsRuntime ───────── OnscripterYuri
            ├─ SiglusRuntime ────── siglus_rs
            ├─ System4 Runtime ──── xsystem4 (AliceSoft)
            ├─ System35 Runtime ─── xsystem35 (AliceSoft)
            ├─ System3 Runtime ──── system3-sdl2 (AliceSoft System 1–3)
            ├─ EntisGLS Runtime ─── EntisGLS / Cotopha (public package)
            ├─ SystemNNN Runtime ─── AetherSystemNNN / Emberfall
            ├─ ShiinaRio Runtime ─── AetherShiinaRio / OpenShiina
            ├─ LiveMaker 3 Runtime ─ AetherLiveMaker / LiveMaker 3 Player
            ├─ N2System Runtime ──── AetherN2System / NitroSharp (experimental NativeAOT integration)
            ├─ Artemis Runtime ──── AetherArtemis (runtime package)
            ├─ CatSystem2 Runtime ─ CatSystem2 (private package)
            ├─ BGI Runtime ──────── BGI / Ethornell (private package)
            ├─ ADVHD Runtime ────── ADV Player HD / WillPlus (private package)
            ├─ SoftPal Runtime ──── SoftPal (private package)
            ├─ Escude Runtime ───── Escu:de / ACPX (private package)
            ├─ SystemC Runtime ──── CandySoft / Interheart (private package)
            └─ YU-RIS Runtime ───── YU-RIS (private package)
```

The default product renderer is **Godot Native**: engine frames are rendered
through Godot-owned `RenderingDevice` resources. **GPU Bridge** is an optional
compatibility and comparison backend for external native GPU render targets,
and **Debug CPU** is a diagnostic fallback only.

## Highlights

- One stable `AetherRuntimePlayer` with a versioned provider ABI for current
  and future runtimes.
- C++17 KiriKiri2 engine core (visual, audio, storage, VM, plugins) as the
  [`AetherKrkr`](https://github.com/AetherKiri/AetherKrkr) submodule.
- OnscripterYuri integration with Godot pointer/touch/keyboard input mapped
  back to ONS events.
- Native ADV Player HD (AdvHD / WillPlus) support through the optional private
  package, with story playback, save/load, backlog, settings, EXTRA, CG viewing
  and scene replay for supported games. Saves and settings live in the game's
  `savedata/` directory;
  existing Aether saves are imported automatically on first launch.
- Independent C++17 YU-RIS runtime in the private package, supporting source
  projects and compiled YBN games. Saves live in each game's `savedata/`
  directory; older per-game application saves are imported without overwriting
  local saves. Read-only game directories use isolated application storage.
- Escu:de / ACPX runtime through the optional private package, using the shared
  native host and game-local Lua resource hooks.
- SystemC ACT/SPT runtime through the private package, with E-mote SDK rendering,
  game-local `savedata/`, original UI, choices, backlog, movies, galleries and replay.
  See [scope and validation](doc/systemc_runtime.md).
- Public EntisGLS / Cotopha desktop runtime for traditional CSX scripts and NOA
  resources, with game-local `savedata/`. See the
  [provider scope and validation](https://github.com/AetherKiri/AetherEntisGLS/blob/aether/aether_runtime/README.md).
- SystemNNN games use the Emberfall runtime, the upstream Android player and game-local PC save slots in `sav/`. See [native playback and controls](bridge/systemnnn_runtime/README.md).
- ShiinaRio (椎名里緒) games use the OpenShiina C++20 runtime via the public [AetherShiinaRio](https://github.com/AetherKiri/AetherShiinaRio) submodule, recognized by a `WARC 1.0`–`1.7` `.war` archive alongside an engine INI header. See [integration notes](bridge/shiinario_runtime/README.md).
- LiveMaker 3 runs through [AetherLiveMaker](https://github.com/AetherKiri/AetherLiveMaker). Import the directory containing the bound EXE or separate VF archive. Loose scripts and tables take precedence over archived resources. Aether reads the original `save.dat` on first use and writes its own per-game save file.
- Experimental NitroSharp / N2System runtime for desktop, Android, and iOS through the public [AetherN2System](https://github.com/AetherKiri/AetherN2System) submodule, with game-directory detection, an in-process NativeAOT host, plain and compressed NPA archives, and early NPS/PAK installations. Packaging includes native text, audio and video dependencies. Android startup and rendering have been tested on a device; iOS has compile verification only and has not been tested on a device. Persistent saves restore script execution, dialogue, scene and media state, with separate game/profile storage under the game’s `savedata/AetherN2System/` directory, shared settings, thumbnails and authored save-menu metadata. Read-only game directories fall back to app storage; existing app-private saves migrate without overwriting game-local saves. Legacy games can use the touch and keyboard save menu; F5/F9 provide quicksave and quickload. Saves use Aether’s own format. Some legacy system-menu operations remain unimplemented; individual game compatibility is still evolving. Web is not supported.
- Export presets for macOS, iOS/iPadOS, Android, Web, and Linux.
- A separate Flash library powered by native Ruffle, with sound, keyboard,
  mouse, touch, and the visual-novel virtual controls.
- Experimental TyranoScript browser-project playback from the visual-novel
  library on macOS, iOS/iPadOS and Android, with isolated saves and virtual keys. See the
  [prototype scope and tests](bridge/tyrano_runtime/README.md).
- Native AliceSoft System 3.5/3.9 playback via xsystem35, with ALD directory
  import, Chinese/Japanese text and optional virtual keys. See the [native host and tested games](bridge/xsystem35_runtime/README.md).
- Native AliceSoft System 1–3 DAT playback via system3-sdl2, preserving translated
  game IDs, UTF-8 and font configuration, with Shift-JIS for original Japanese games.
  Virtual keys default off. See the [native host and validation](bridge/system3_runtime/README.md).
- Native AliceSoft System 4 playback via the bundled xsystem4 runtime, with
  directory import, Chinese/Japanese text, audio, movies and optional virtual keys.
  See the [native host and validation](bridge/xsystem4_runtime/README.md).
- Runtime-selectable render backend with persisted settings.
- Native Ren’Py 6, 7 and 8 playback on macOS, iOS/iPadOS, Android and Linux, inside the
  existing Aether window, with game-local `savedata/` and optional virtual keys.
  Older Aether saves are imported automatically; read-only game directories
  retain isolated application storage. See the
  [native host and validation](bridge/renpy_runtime/README.md).
  The game detail page lets you override automatic SDK detection. With Ren’Py 8,
  translation directories declared by `LCHH_RENPY_PATCH_SEARCHPATH` in the
  game's `environment.txt`, including their RPA archives, load before original data.
- Bundled multilingual KAG3 demo, playable from the library and deletable by
  the player.
- Smoke, render, interaction, performance, and manual-repro probe scripts.
- Manual compatibility notes for tested titles in
  [`doc/verified_games.md`](doc/verified_games.md).

In iOS and macOS Release distribution builds, Minori requires an active 30-day
coffee entitlement. KiriKiri, WHITE ALBUM2 (Leaf TtT / WA2), ONScripterYuri,
Artemis, CatSystem2, SoftPal, ADV Player HD, and YU-RIS are generally available.
Debug builds and Android/Linux releases do not enforce this coffee requirement.

## Upstream Engine Repositories

The following engine forks are used by Aether. Each row links to the Aether
integration repository and the original upstream project.

| Engine | Aether fork | Original repository |
| --- | --- | --- |
| OnscripterYuri | [AetherKiri/OnscripterYuri](https://github.com/AetherKiri/AetherONScripterYuri) | [YuriSizuku/OnscripterYuri](https://github.com/YuriSizuku/OnscripterYuri) |
| Siglus | [AetherKiri/AetherSiglus](https://github.com/AetherKiri/AetherSiglus) | [xmoezzz/siglus_rs](https://github.com/xmoezzz/siglus_rs) |
| MAGES / impacto | [AetherKiri/AetherMAGES](https://github.com/AetherKiri/AetherMAGES) | [CommitteeOfZero/impacto](https://github.com/CommitteeOfZero/impacto) |
| CMVS | [AetherKiri/AetherCMVS](https://github.com/AetherKiri/AetherCMVS) | [Shizuku-in/cmvs-rs](https://github.com/Shizuku-in/cmvs-rs) |
| AliceSoft System 4 | [AetherKiri/xsystem4](https://github.com/AetherKiri/AetherSystem4) | [nunuhara/xsystem4](https://github.com/nunuhara/xsystem4) |
| AliceSoft System 3.5 / 3.9 | [AetherKiri/xsystem35-sdl2](https://github.com/AetherKiri/AetherSystem35) | [kichikuou/xsystem35-sdl2](https://github.com/kichikuou/xsystem35-sdl2) |
| AliceSoft System 1–3 | [AetherKiri/system3-sdl2](https://github.com/AetherKiri/AetherSystem3) | [kichikuou/system3-sdl2](https://github.com/kichikuou/system3-sdl2) |
| EntisGLS / Cotopha | [AetherKiri/EntisGLS-SDL3](https://github.com/AetherKiri/AetherEntisGLS) | [nL6DHZc3RhMnC/EntisGLS-SDL3](https://github.com/nL6DHZc3RhMnC/EntisGLS-SDL3) |
| SystemNNN / Emberfall | [AetherKiri/AetherSystemNNN](https://github.com/AetherKiri/AetherSystemNNN) | [PorisRora/SystemNNN-Emberfall](https://github.com/PorisRora/SystemNNN-Emberfall) |
| ShiinaRio / OpenShiina | [AetherKiri/AetherShiinaRio](https://github.com/AetherKiri/AetherShiinaRio) | [kagaminehaku/OpenShiina](https://github.com/kagaminehaku/OpenShiina) |
| LiveMaker 3 | [AetherKiri/AetherLiveMaker](https://github.com/AetherKiri/AetherLiveMaker) | [Tabing010102/livemaker_player](https://github.com/Tabing010102/livemaker_player) |
| N2System / NitroSharp | [AetherKiri/AetherN2System](https://github.com/AetherKiri/AetherN2System) | [CommitteeOfZero/nitrosharp](https://github.com/CommitteeOfZero/nitrosharp) |

## Flash Library

Import `.swf` files or folders from the Flash category on macOS, Linux, and
Android. Folders retain their hierarchy, and search can find nested SWFs.
On iOS, copy files or folders into **Files → On My iPhone/iPad → Aether → Flash**,
then refresh the Flash library. Local relative assets are resolved beside the
SWF; SharedObject saves persist between sessions. Playback fills the available
area. Back and Refresh appear only while the menu options are open; showing
virtual keys hides the header again.
The player uses the same virtual keyboard and pointer controls as visual novels,
with arrow keys on the virtual joystick.

Playback compatibility follows Ruffle. This native integration currently loads
local content; browser scripting, remote downloads, and Web exports are not
supported by the Flash player.

## Platform Support

| Platform | Minimum | Product package |
| --- | --- | --- |
| macOS | macOS 13.0 (Ventura) | App Store (Apple Silicon) |
| iOS / iPadOS | iOS / iPadOS 16.0, `arm64` | App Store; simulator builds for development |
| Android | Android 8.0 (API 26), `arm64-v8a` | GitHub Release APK |
| Web | Browser with wasm SIMD + threads, `SharedArrayBuffer`, COOP/COEP | Experimental self-hosted export, currently unmaintained |
| Linux | `x86_64` | GitHub Release archive; build from source via `./build.sh linux release` |
| Windows | Build from source | Native targets compile locally |

### Godot games

Import a game folder containing a standalone Godot 4 `.pck`, or select the
pack in the file importer. On macOS, iOS, Android and Linux, Aether builds
with the private project player run the game's GDScript, scenes, graphics
and audio in the launcher's own Godot
4.7.2 engine and window. The upper-left Aether button returns to the library.

Game files are read directly from the pack. Each game's native `user://` files
live in its Aether save bank. The player supports standalone GDScript projects
through Godot 4.7 that can use the current platform's renderer and resource
formats. .NET games, required external native extensions and encrypted project
packs need additional support. Private builds compile and cache the matching
host export binary during packaging. Source launches need this host as well.

## Repository Layout

| Area | Path | Purpose |
| --- | --- | --- |
| Product | `apps/godot_app/` | Godot project: scenes, settings UI, library, export presets. |
| ABI | `abi/` | Stable C ABI the host uses to drive the C++ engines. |
| Glue | `bridge/godot_extension/` | GDExtension host entry points. |
| | `bridge/krkr2_runtime/` | KiriKiri2 integration glue (legacy engine implementation, host hooks). |
| | `bridge/onscripter_runtime/` | Headless OnscripterYuri host, frame capture, input bridge. |
| | `bridge/siglus_runtime/` | Siglus provider and build-time integration patches. |
| | `bridge/flash_runtime/` | Ruffle static library and native playback/input/audio bridge. |
| | `bridge/entisgls_runtime/` | Build integration for the public EntisGLS / Cotopha provider. |
| | `bridge/livemaker_runtime/` | LiveMaker 3 provider, audio device and FFmpeg integration. |
| | `bridge/n2system_runtime/` | Experimental N2System provider and desktop/mobile NativeAOT host bridge. |
| Engines | `packages/AetherKrkr/` | KiriKiri2 engine runtime submodule. |
| | `packages/AetherONScripterYuri/` | Public OnscripterYuri submodule. |
| | `packages/AetherSiglus/` | Public Siglus runtime submodule. |
| | `packages/ruffle/` | Pinned upstream Flash runtime submodule (kept pristine). |
| | `packages/AetherInternal/` | Optional private runtimes, including Escude and SystemC, plus E-mote/Live2D support; public builds work without it. |
| | `packages/AetherNeXAS/` | Optional private native NeXAS runtime submodule. |
| | `packages/AetherSoftPal/` | Optional private native SoftPal runtime submodule. |
| | `packages/AetherEntisGLS/` | Public EntisGLS / Cotopha runtime submodule and provider. |
| | `packages/AetherLiveMaker/` | Public LiveMaker 3 runtime and NativeAOT host. |
| | `packages/AetherN2System/` | Public NitroSharp / N2System runtime submodule. |
| Support | `demos/aetherkiri-kag3/` | Source of the built-in KAG3 demo. |
| | `tests/` | Unit tests, fixtures, and portable probe profiles. |
| | `tools/` | Developer and compatibility tools (xp3 archive tools). |
| Docs | `doc/` | Development guide, diagnostics, plugin notes, verified games, release guide. |

## Getting Started

### Prerequisites

| Tool | Needed for | Notes |
| --- | --- | --- |
| CMake 3.28+, Ninja | All builds | |
| NASM | Native FFmpeg | |
| vcpkg | All builds | `.devtools/vcpkg` or `VCPKG_ROOT` |
| Godot 4.7 | Exports | `/Applications/Godot.app` or `GODOT_BIN=/path/to/Godot` |
| Current stable Rust (rustup) | Flash, Siglus, Minori | `rustup update stable`; use `RUSTUP_TOOLCHAIN=stable` consistently for all native runtimes |
| .NET 10+ SDK | N2System and LiveMaker NativeAOT hosts | Both require the SDK and a native compiler toolchain for the target platform |
| Java 17+ | Flash player builtins | `java` on PATH; on macOS, e.g. `brew install openjdk@17` and add its `bin` directory to PATH |
| Xcode | macOS / iOS | CI pins Xcode 27.1 on the `xcode-27` ARM64 runner; see [release toolchain](doc/release.md) |
| Android SDK/NDK | Android | NDK `28.1.13356709`; `ANDROID_HOME` or `$HOME/Library/Android/sdk` |
| Emscripten (emsdk) | Web | `emcc`/`em++`/`emar` on PATH; Godot dlink templates (`web_dlink_*.zip`) |
| Node.js + npm | Web dev server | TypeScript/Vite |
| E-mote SDK | Private E-mote builds | `packages/AetherInternal/tools/install_emote_sdk.sh` |

### Build

[Build a single runtime and check required packages](doc/runtime_dependencies.md).

```bash
git submodule update --init \
  packages/AetherUnzip packages/AetherKrkr packages/AetherArtemis packages/AetherONScripterYuri \
  packages/AetherMAGES packages/AetherCMVS packages/AetherEntisGLS packages/AetherShiinaRio \
  packages/AetherSystem3 packages/AetherSystem35 packages/AetherSystem4 packages/AetherSystemNNN \
  packages/AetherSiglus packages/AetherMinori packages/ruffle \
  packages/AetherN2System packages/ReMajiro packages/AetherLiveMaker
./build.sh macos debug        # or: macos release / ios debug --simulator /
                               # ios release / android debug --abi=arm64-v8a /
                               # web debug / linux release
```

These public runtime submodules are used by the default build
(the engine repository is a hard configure requirement; Siglus and Minori
degrade gracefully without a Rust toolchain, but the checkouts must be
present; Flash requires current stable Rust and Java). Set
`AETHERKIRI_ENABLE_FLASH=OFF` to build without Flash playback.
`AetherInternal`, `AetherELIQ`, `AetherNeXAS`, `AetherSoftPal`, `tjs2Decompiler`, and `rfvp` are
optional — see [Optional Components](#optional-components).

macOS and Android arm64 builds enable `ReMajiro` by default. Its URL in `.gitmodules` uses SSH. Without SSH credentials, use the same HTTPS mapping as the GitHub-hosted runners.

```bash
git config --global url."https://github.com/".insteadOf git@github.com:
```

If you are upgrading a checkout from before the runtime submodules were renamed, save any local changes in those submodules and deinitialize their old paths before updating Aether. Then run `git submodule sync --recursive` and initialize the new paths for the runtimes you use. Configure into a fresh CMake build directory if the old build directory still points to the previous paths.

The scripts build the native engine and Godot host library, stage them under
`apps/godot_app/bin/`, and run the matching Godot export preset when Godot is
available. Linux exports bundle the required vcpkg shared libraries beside the
executable.
The four native platform build scripts also prepare and bundle the pinned
Ren’Py runtime; their first build requires downloading the upstream SDK inputs.

Run `git submodule update --init packages/AetherLiveMaker` to include the pinned `aether` branch revision in default native builds. Use the CMake option `AETHERKIRI_ENABLE_LIVEMAKER` to select this runtime explicitly or `AETHERKIRI_LIVEMAKER_DIR` to use a local checkout. Web builds do not support NativeAOT.

The N2System submodule pins a commit from its `aether` integration branch. N2System follows `AETHERKIRI_RUNTIMES_DEFAULT` on supported desktop, Android ARM64, and iOS builds and is enabled by default; Web defaults to disabled. Initialize its sources separately with `git submodule update --init --recursive packages/AetherN2System`, or set `AETHERKIRI_ENABLE_N2SYSTEM=OFF` in CMake to omit the runtime and its .NET build dependency.

### Optional Components

- **RFVP on Android** is included in the arm64-v8a CI APKs. For local builds, run `git submodule update --init packages/rfvp` before `./build.sh android release`. The script enables RFVP when the checkout is present. Set `AETHERKIRI_ENABLE_RFVP=OFF` to omit it. See the [RFVP build notes](bridge/rfvp_runtime/README.md#build).

- **Private package** — maintainers with access to the complete E-mote and
  native Live2D implementations can enable them before building:

  ```bash
  git submodule update --init packages/AetherInternal
  packages/AetherInternal/tools/install_emote_sdk.sh
  ```

  CMake enables the package automatically when present; a package/API
  mismatch stops configuration instead of building an incompatible
  combination. Trusted runs of the `Build` workflow use the `AETHERSECRET`
  read-only SSH key; fork and Dependabot runs use the public fallback. Use
  `-DAETHERKIRI_ENABLE_INTERNAL=OFF` to test the public fallback explicitly.

- **NeXAS** ships in native release builds. Import the game data directory
  to let the provider identify the game. Maintainers can run
  `git submodule update --init packages/AetherNeXAS` or set
  `AETHERKIRI_NEXAS_DIR` to an existing checkout. Movies use the shared
  KiriKiri media backend. Set `AETHERKIRI_ENABLE_NEXAS=OFF` for a public
  build. Trusted CI uses the read-only `AETHER_NEXAS_DEPLOY_KEY` and checks
  the native image inside each package before upload.

- **Luca runtime** — Native builds with `./build.sh` detect `packages/AetherLuca` or the checkout at `AETHERKIRI_LUCA_DIR` unless `AETHERKIRI_WITH_INTERNAL=false`. Set `AETHERKIRI_ENABLE_LUCA=OFF` to opt out. Direct CMake builds require `-DAETHERKIRI_ENABLE_LUCA=ON`. Keep the original EXE and the full `files` or `base/files` directory together. The experimental provider reads archive declarations from the EXE without running it. Leave the startup script blank for normal playback. An explicit script opens a diagnostic session. See [save transfer](doc/game_save_transfer.md#lucasystem) and [verification scope](doc/runtime_regression.md#lucasystem).

- **QLIE runtime** — initialize `packages/AetherELIQ` with
  `git submodule update --init packages/AetherELIQ` for native builds. It
  is enabled by default when the package is present and default runtimes are
  enabled. Set `AETHERKIRI_ELIQ_DIR` to use a local checkout or
  `AETHERKIRI_ENABLE_QLIE=OFF` to omit the provider. Trusted native builds
  use the `AETHER_ELIQ_DEPLOY_KEY` read-only key. Web builds omit QLIE.

- **SoftPal runtime** — maintainers with access to the private provider can
  initialize its pinned submodule before a native build:

  ```bash
  git submodule update --init packages/AetherSoftPal
  ```

  `build.sh` enables it when checked out; an explicit
  `AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=OFF` tests the build without it. Trusted
  CI checks out the pinned commit with the read-only
  `AETHER_SOFTPAL_DEPLOY_KEY` secret and builds the provider, while fork and
  Dependabot builds leave it disabled.

- **Runtime checkout overrides** — each submodule accepts a local checkout
  path for engine-side hot iteration without committing a gitlink bump:
  `AETHERKIRI_KRKR_DIR`, `AETHERKIRI_ONSCRIPTERYURI_DIR`,
  `AETHERKIRI_SIGLUS_DIR`, `AETHERKIRI_MINORI_DIR`, `AETHERKIRI_RFVP_DIR`,
  `AETHERKIRI_INTERNAL_DIR`, `AETHERKIRI_SOFTPAL_DIR`, and `AETHERKIRI_N2SYSTEM_DIR`.

- **TJS2 analysis helper** — `git submodule update --init
  packages/tjs2Decompiler` (see
  [development.md](doc/development.md#compiled-tjs2-analysis)).

- **Linux bootstrap** — the Linux environment is project-local and keeps all
  tool downloads in `.aetherkiri-cache/` (override with
  `AETHERKIRI_CACHE_DIR`):

  ```bash
  ./tools/setup_linux.sh
  ```

## Run

### macOS

```bash
./build.sh macos release
open out/godot/macos/release/Aether.app
```

Run the debug build from a terminal to inspect logs, or pass a local test game
for the current run only:

```bash
AETHERKIRI_GAME_PATH="/path/to/game" \
  out/godot/macos/debug/Aether.app/Contents/MacOS/Aether
```

### iOS / iPadOS

```bash
./build.sh ios debug --simulator     # simulator
./build.sh ios release               # device (Xcode project in out/godot/ios/release/)
```

Install the device build with Xcode, or from the command line:

```bash
xcodebuild -project out/godot/ios/release/Aether.xcodeproj \
  -scheme Aether -configuration Release \
  -destination 'generic/platform=iOS' -allowProvisioningUpdates build
xcrun devicectl device install app --device <id> <path>/Aether.app
```

Copy games through the Files app into
`On My iPhone/iPad → Aether → Games`, then tap refresh in the app.

### Android

```bash
./build.sh android debug --abi=arm64-v8a
adb install -r out/godot/android/debug/Aether-debug.apk
adb shell am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.aetherkiri.aether.debug
```

Aether Debug (`com.aetherkiri.aether.debug`) installs alongside Aether (`org.github.krkr2.aetherkiri`). Each has its own private files and directory permissions. Both can still write saves inside the same selected game folder. Back up saves before switching builds.

Android builds strip non-runtime native symbols from the packaged libraries, including in Debug builds. Full symbols remain in `out/android/arm64-v8a/debug` for native debugging and crash symbolication. To package Debug libraries with their full symbols, run `KEEP_ANDROID_DEBUG_SYMBOLS=1 ./build.sh android debug`.

The release APK (`out/godot/android/release/Aether-release.apk`) is unsigned
until a release keystore is configured — sign it with `apksigner` before
distributing.

### Web

```bash
source /path/to/emsdk/emsdk_env.sh
./build.sh web debug
npm install && npm run web:dev:debug   # serves with the required COOP/COEP headers
```

The export lands in `out/godot/web/<debug|release>/index.html`. Cloud
deployments import games through the browser's file/directory picker and mount
the authorized files with on-demand Range reads; saves persist to the site's
IndexedDB-backed `/userfs`. For local development only, Vite can expose a
read-only test game root via `AETHERKIRI_GAME_ROOT` (see
[development.md](doc/development.md)).

## Render Backends

| Backend | Role |
| --- | --- |
| Godot Native | Default product path — Godot-owned GPU rendering. |
| GPU Bridge | Optional backend for external GPU render targets (compatibility, comparison). |
| Debug CPU | RGBA readback/upload fallback, diagnostics only. |

The settings UI persists the selection and warns when switching during a game
session, because render resources must be recreated.

## Runtime Notes

- **ONScripter games** are detected by their markers (`0.txt`, `00.txt`,
  `nscript.dat`, `nscr_sec.dat`, `nscript.___`, `onscript.nt2`,
  `onscript.nt3`). Saves are written to the game's `savedata/` directory so
  they survive app updates; the default script encoding matches upstream (GBK)
  and can be overridden with `AETHERKIRI_ONS_ENCODING=gbk|sjis|utf8`. ONS
  `mpegplay`/`avi`/`movie` commands share Aether's FFmpeg media pipeline.
  Integration permission and licensing are recorded in
  [upstream issue #75](https://github.com/YuriSizuku/OnscripterYuri/issues/75).
- **CMVS games** keep gameplay slots, system progress, settings and font
  preferences in the game's `savedata/` directory. Existing Aether saves are
  imported once without overwriting local files; read-only game directories
  retain isolated application storage.
- **Built-in demo** — the multilingual Aether KAG3 demo ships inside the
  app package and is staged into the library on first launch, using the same
  flow as an imported game. Deleting it removes the staged copy and its saves.
  Source: [`demos/aetherkiri-kag3/`](demos/aetherkiri-kag3/).

## Game-local Lua Hooks

BGI, YU-RIS, ADVHD, SoftPal, CatSystem2, Escude, SystemC and EntisGLS share the
same `aether` Lua API.
Place a UTF-8 `aether.lua` in the game root to prepare resource overrides once
per game launch. Supported translation packages load automatically; Lua is an
optional fallback for custom patches. Explicit Lua resources take priority over
native translation resources, followed by the original game resources.

```lua
assert(aether.api_version == 1)
if aether.exists("translation") then
    aether.mount_dir("translation")
    -- Set the encoding only when the engine and translated script need it.
    -- EntisGLS CSX retains its native Unicode format.
end
```

The mounted files must use the target engine's resource names and formats.
See the [Lua API reference](bridge/game_hooks/README.md) or
[中文接口文档](bridge/game_hooks/README.zh-CN.md) for file access, decompression,
transcoding, fonts, engine differences, limits and examples.

## Testing & Probes

```bash
AETHERKIRI_SMOKE_GAME="/path/to/game" \
  /Applications/Godot.app/Contents/MacOS/Godot --headless \
  --path apps/godot_app --script res://scripts/smoke_test.gd
```

Probe configuration (`AETHERKIRI_TEST_CONFIG`), render/interaction/performance
probes, profile fields, and the validation checklist are documented in
[development.md](doc/development.md#test-profiles-and-probes). The repository
also ships a minimal ONS fixture (`tests/fixtures/onscripter_smoke`) and an
ONScripter movie-command fixture
(`tests/fixtures/onscripter_movie_smoke/video.avi`).

## Releases

Tagged releases (SemVer) drive the `Release` workflow: App Store signing,
upload to App Store Connect, and the GitHub Release. See
[doc/release.md](doc/release.md) for the required repository secrets and the
store packaging flow.

## Documentation

| Document | Contents |
| --- | --- |
| [Game-local Lua API](bridge/game_hooks/README.md) · [简体中文](bridge/game_hooks/README.zh-CN.md) | Shared resource hooks, native translation precedence, encoding, fonts and examples. |
| [`doc/development.md`](doc/development.md) | Developer guide: architecture, file roles, build, testing, probes, debugging. |
| [`doc/diagnostics.md`](doc/diagnostics.md) | In-app debugger, one-command collection, evidence-first investigation. |
| [`doc/krkr2_plugins.md`](doc/krkr2_plugins.md) | KiriKiri2 plugin notes. |
| [`doc/verified_games.md`](doc/verified_games.md) | Manually smoke-tested games. |
| [`doc/release.md`](doc/release.md) | Tagged release and App Store signing guide. |
| [`tools/README.md`](tools/README.md) | Tools. |

## License

Aether is distributed under GPL-3.0-or-later (`LICENSE`); third-party
notices are preserved in `THIRD_PARTY_LICENSES.md`. For Apple App Store
distribution, `COPYING.iOS` records the limited additional permission granted
by approving copyright holders solely for the official Aether iOS or macOS
release, or a distributor they authorize in writing; third-party forks and
derivative apps may not rely on that permission, which neither grants rights
in upstream or third-party material on behalf of other copyright holders nor
revokes rights already granted by the GPL.

The Aether app icons are covered by the
[Aether-Branding copyright notice](https://github.com/AetherKiri/Aether-Branding/blob/main/COPYRIGHT.md).
