# Aether Flutter playback host

The macOS arm64 preview uses the shared launch router, `RuntimeSession`,
`engine_*` and Provider v1 in this repository. This build includes
ONScripterYuri, AliceSoft System 1–3, System 3.5/3.9, N2System and SystemNNN.
The macOS adapter feeds native RGBA frames into a Flutter texture and forwards keyboard, mouse and app activity.
The preview opens to the Astryx navigation, game library and settings layout
from the Godot app. The player follows Godot's black letterbox, loading card and
exit confirmation. On iOS 26 the compact shell can embed UIKit's Liquid Glass
tab bar through the local iOS plugin. The plugin requires an iOS runner built
with Xcode 26 so UIKit supplies the new material. The Flutter navigation bar
also serves as the fallback for earlier iOS versions and the other platforms.

CatSystem2 is an optional Apple Silicon macOS provider. Initialize the pinned
KiriKiri and AetherInternal packages, then prepare the SDK from the private
package's bundled macOS archive.

```sh
git submodule update --init --recursive packages/AetherKrkr packages/psdfile packages/AetherInternal
packages/AetherInternal/tools/install_emote_sdk.sh --platform macos
AETHERKIRI_ENABLE_CATSYSTEM2=ON apps/flutter_app/build_macos.sh --no-pub
```

The preview registers CatSystem2 through the original provider and uses the
game's existing `savedata` bank for its slots, global state, and configuration.
Run `integration_test/catsystem2_playback_test.dart` with
`--dart-define=AETHER_EXPECT_CATSYSTEM2=true` to exercise the generated FES
title, settings, and story slot through the Flutter library. Validation uses
generated software-rendered content. E-mote model playback on older macOS
versions has not been verified.

### iOS preview

On a Mac with Xcode 26 or newer, Flutter 3.41.6, CocoaPods, CMake, Ninja,
current stable Rust and Java 17 or newer, run from the repository root:

```sh
(cd apps/flutter_app && flutter pub get --enforce-lockfile)
python3 .github/scripts/bootstrap-ci-vcpkg.py .devtools/vcpkg
git submodule update --init --recursive packages/AetherUnzip
git submodule update --init packages/AetherONScripterYuri
git submodule update --init --recursive packages/AetherSystem3
git submodule update --init --recursive packages/AetherSystem35
git submodule update --init packages/AetherSystemNNN
git submodule update --init packages/ruffle
rustup target add aarch64-apple-ios-sim x86_64-apple-ios
apps/flutter_app/build_ios.sh --simulator --debug --no-pub
xcrun simctl install booted apps/flutter_app/build/ios/iphonesimulator/Runner.app
xcrun simctl launch booted org.github.krkr2.aetherFlutterIOSPreview
```

**Import** opens Files for a game folder or compressed archive. The preview
keeps an access bookmark and the shared native detector supplies the runtime
and launch hint. ONScripterYuri, AliceSoft System 1–3, System 3.5/3.9 and
SystemNNN run through the shared native session. The iOS simulator job
exercises importing, playing and reopening with game-local saves, plus video
and interactive Flash playback.
Device builds use the `aarch64-apple-ios` Rust target.

The Flash persistence smoke generates an AVM1 movie and checks its frame,
touch input and movie-scoped SharedObject through the Flash library.

```sh
python3 tests/native_flash_session/make_playback_fixture.py /tmp/aether-flash-fixture.swf
cd apps/flutter_app
fixture="$(base64 < /tmp/aether-flash-fixture.swf | tr -d '\n')"
flutter test -d <simulator-id> integration_test/flash_playback_test.dart \
  "--dart-define=AETHER_FLASH_PERSISTENCE_FIXTURE=$fixture"
```

An optional iOS device build can link N2System's NativeAOT runtime into the
same playback framework. Install the .NET 10 SDK and initialize
`packages/AetherN2System` before building:

```sh
git submodule update --init packages/AetherN2System
AETHERKIRI_ENABLE_N2SYSTEM=ON apps/flutter_app/build_ios.sh --release
```

N2System uses the existing game-local `savedata/AetherN2System` directory.

The optional Ren’Py player uses the prepared SDK for the target. To stage
Ren’Py for an arm64 simulator, run:

```sh
python3 tools/prepare_renpy_runtime.py ios-simulator --output "$PWD/out/renpy-ios-simulator-sdk"
AETHER_RENPY_SDK="$PWD/out/renpy-ios-simulator-sdk" apps/flutter_app/build_ios.sh --simulator --debug
```

Use the `ios` SDK target for an iPhoneOS build. Use the prepared SDK
matching the runner’s platform and architectures. The library still imports
Ren’Py folders when the SDK is absent and reports playback as unavailable.

### Android playback preview

Use Flutter 3.41.6, Java 17 or newer, CMake, Ninja and the Android SDK with
platform 36 and NDK `28.2.13676358`. Run these commands from the repository root.

```sh
python3 .github/scripts/bootstrap-ci-vcpkg.py .devtools/vcpkg
git submodule update --init packages/AetherONScripterYuri
git submodule update --init --recursive packages/AetherSystem3
git submodule update --init packages/AetherSystem35
(cd apps/flutter_app && flutter pub get --enforce-lockfile)
apps/flutter_app/build_android.sh --debug --no-pub
```

Set `ANDROID_HOME` to the SDK directory. The build stages one ABI per APK,
`arm64-v8a` by default. Set `AETHER_ANDROID_ABI=x86_64` to target an x86-64
emulator. The Android Flutter preview runs ONScripterYuri, AliceSoft System 1–3
and System 3.5/3.9 via the shared native session. Its provider list comes from
the libraries packaged in the APK. Set `AETHERKIRI_ENABLE_ONSCRIPTER`,
`AETHERKIRI_ENABLE_SYSTEM3`, or `AETHERKIRI_ENABLE_XSYSTEM35` to `OFF` to omit
that provider. The shared detector still recognizes game folders and reports
missing providers. TyranoScript runs in the Android system WebView and supports
unpacked HTML projects and Electron `app.asar` packages.

**Import** opens Android's folder picker and copies the selected tree into the
app's private library. Games reopen from this copy after a restart. ONS saves
use `savedata` inside the copy. AliceSoft uses the `savedata/system3` and
`savedata/xsystem35` banks. TyranoScript keeps its saves in
`savedata/tyranoscript/local_storage.json`. Clearing the runtime cache removes
prepared ASAR resources and keeps the save file. Selecting the same source
again keeps its existing local files and saves. The app keeps the source folder intact.

The playback integration suite uses the repository's interactive ONS and AliceSoft fixtures.

```sh
apps/flutter_app/build_android.sh --debug --native-only
cd apps/flutter_app
flutter -d emulator-5554 test integration_test/android_playback_test.dart \
  "--dart-define=AETHER_ONS_INTERACTIVE=$(base64 < ../../tests/fixtures/onscripter_smoke/interactive/0.txt | tr -d '\n')"
flutter -d emulator-5554 test integration_test/tyrano_playback_test.dart
```

The Android System 4 preview is opt-in. Put Bison 3 and Flex on `PATH`,
initialize the runtime, and build its GLES renderer and media dependencies.

```sh
git submodule update --init packages/AetherSystem4
AETHERKIRI_ENABLE_XSYSTEM4=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Import a game directory containing the AIN and its INI. Saves use the same
`savedata/xsystem4/<script-identity>` bank as the Apple previews. For the
Android integration suite, add `--dart-define=AETHER_EXPECT_XSYSTEM4=true`
and `--dart-define=AETHER_EXPECT_XSYSTEM4_FRAME=true` to exercise the AIN
fixture’s startup dialogs, rendered frame, and checkpoint reload.

The Android SystemNNN preview uses the in-app player with the shared movie
decoder. Initialize the runtime and enable it before building.

```sh
git submodule update --init packages/AetherSystemNNN
AETHERKIRI_ENABLE_SYSTEMNNN=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Import a game directory containing `spt/sys.spt`. Numbered PC slots and
Emberfall system progress use the game's existing `sav` directory. F5 and F9
quick-save and quick-load. Add `--dart-define=AETHER_EXPECT_SYSTEMNNN=true`
to the Android integration suite to exercise the startup movie, game input,
and reopening a PC save.

### macOS playback preview

Install Flutter 3.41.6, Xcode, CocoaPods, CMake, Ninja, vcpkg, current stable
Rust, Java 17 or newer and the .NET 10 SDK. Run from the repository root:

```sh
git submodule update --init packages/AetherONScripterYuri
git submodule update --init --recursive packages/AetherSystem3
git submodule update --init --recursive packages/AetherSystem35
git submodule update --init packages/AetherSystemNNN
git submodule update --init --recursive packages/AetherUnzip
git submodule update --init packages/AetherN2System
git submodule update --init packages/ruffle
apps/flutter_app/build_macos.sh
open 'apps/flutter_app/build/macos/Build/Products/Debug/Aether Flutter Preview.app'
```

Set `FLUTTER_BIN` and `VCPKG_ROOT` if they are outside the default locations.
Set `VCPKG_INSTALLED_DIR` to reuse a macOS arm64 vcpkg installation. Choose a
writable game folder with **Import**, then select it in **Games**. The preview
keeps its own library along with the Cards/List view and recent play history.
**Settings → Interface** saves the theme, background effects and language
preference. System 1–3 uses the same game-local
`savedata` root as Godot. ONS prefers its game-local saves and can fall back
to the preview app's sandbox. N2System bundles its NativeAOT runtime and
media libraries and uses the same game-local save path as Godot,
`savedata/AetherN2System`. SystemNNN reads and writes its existing `sav`
directory, including existing case variants. On both Apple platforms the
fixture exercises its startup movie, pause and resume, and PC quicksave
and quickload. Use a game copy for compatibility testing.

The optional macOS MAGES. player runs Impacto with a Metal renderer and the same
`savedata/mages/saves/<profile>` save bank as Godot. Install Xcode’s Metal
Toolchain component and use CMake 4.4.3 or newer for the pinned avcpp
dependency. Make the `glslang` and `spirv-cross` command-line
tools available on `PATH` or in your vcpkg installation.

```sh
git submodule update --init packages/AetherMAGES packages/AetherKrkr
AETHERKIRI_ENABLE_MAGES=ON apps/flutter_app/build_macos.sh
```

The build bundles the pinned Impacto library and engine data. The app lists
MAGES. playback when its Metal device and engine data are available.

The optional macOS SiglusEngine player uses the pinned Siglus VM and its
offscreen WGPU renderer. The engine keeps its existing game-local `savedata`
or `save_chs` directory, which the library’s save transfer also uses.

```sh
git submodule update --init packages/AetherSiglus packages/AetherKrkr
AETHERKIRI_ENABLE_SIGLUS=ON apps/flutter_app/build_macos.sh
```

The optional macOS BGI/Ethornell player uses the pinned AetherInternal
provider and the shared audio and movie adapters. BGI keeps its game-local
`savedata` directory, with a per-game fallback in app storage when the game
directory cannot host a save bank. With access to AetherInternal, run:

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_BGI=ON apps/flutter_app/build_macos.sh
```

The optional macOS KaGuYa player uses the pinned AetherInternal provider.
It stores progress by game directory in app storage and can read existing
native `Save` files from the game directory. Build it with the following commands if you have access to the package.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_KAGUYA=ON apps/flutter_app/build_macos.sh
```

The optional macOS Escu:de / ACPX player uses the pinned AetherInternal
provider and keeps portable saves under the imported game's `savedata`
directory. It supports WAV and Ogg playback, pitch, pan, and loop points.
DirectSound effects remain available through the Godot player.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_ESCUDE=ON apps/flutter_app/build_macos.sh
```

The optional macOS ADVHD player uses the pinned AetherInternal provider,
Metal rendering and the game's existing save files. The opt-in adds the
vcpkg fragment compiler feature. For E-mote asset playback, stage the official
macOS SDK before building.

```sh
git submodule update --init packages/AetherInternal
bash packages/AetherInternal/tools/install_emote_sdk.sh --platform macos
AETHERKIRI_ENABLE_ADVHD=ON apps/flutter_app/build_macos.sh
```

The optional macOS YU-RIS player uses the pinned AetherInternal provider.
It uses the portable `savedata` directory and can reopen an existing
per-game save bank. Embedded Flash uses the game cache's Flash bank and
can recover SharedObjects from Godot's hosted bank where the app has access.
Multi-window presentation remains available through Godot. E-mote requires
the optional SDK.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_YURIS=ON apps/flutter_app/build_macos.sh
```

The optional macOS SystemC player uses the pinned AetherInternal provider.
The provider writes to the game's `savedata` directory and can bring forward
matching saves from the original per-game Godot bank. The native host links
the SystemC E-mote adapter when the KiriKiri glue includes the official SDK.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_SYSTEMC=ON apps/flutter_app/build_macos.sh
```

The optional macOS Ren’Py player embeds the existing SDL and Python host.
Stage the pinned SDK with Python 3.12 or newer and pass its output
directory to the Flutter build.

```sh
python3 tools/prepare_renpy_runtime.py macos --output "$PWD/out/renpy-macos-sdk"
AETHER_RENPY_SDK="$PWD/out/renpy-macos-sdk" apps/flutter_app/build_macos.sh
```

Both Apple runners use the shared save-bank layout, including the game’s
`savedata` directory.

Run `flutter test -d macos --dart-define=AETHER_EXPECT_RENPY=true
integration_test/renpy_playback_test.dart` from `apps/flutter_app` after
staging the SDK. Omit the define to check a build without the SDK.

The optional WA2 provider uses the same game-directory save slots and
`savedata/wa2` system flags as Godot. The shared media adapters play its
music, sound effects, voices and movies. With access to AetherLeafTtt, run:

```sh
git submodule update --init packages/AetherLeafTtt
AETHERKIRI_ENABLE_WA2=ON apps/flutter_app/build_macos.sh
```

Add `--dart-define=AETHER_EXPECT_WA2=true` to the integration test command
below for an opt-in build. This imports an asset-free WA2 fingerprint,
checks fallback title frames and reopens the session. The public workflow
exercises media through synthetic providers. Playback with retail WA2
assets is pending.

For the optional macOS Minori preview, initialize `packages/AetherMinori`
and set `AETHERKIRI_ENABLE_MINORI=ON` when running `build_macos.sh`.
Minori uses its existing game-local `savedata/minori` directory.

For the optional macOS AliceSoft System 4 preview, initialize
`packages/AetherSystem4` recursively, put Bison 3 and Flex on `PATH`, and set
`AETHERKIRI_ENABLE_XSYSTEM4=ON` when running `build_macos.sh`. A custom vcpkg
installation needs `cglm`, `libffi`, and `libsndfile[core,external-libs]` in
addition to the base dependencies. Import a System 4 directory containing an
AIN script and its INI. Saves use the existing
`savedata/xsystem4/<script-identity>` bank.
The same option enables System 4 when running `build_ios.sh`. The iOS build
installs the provider's additional vcpkg dependencies for each target.

For the optional macOS ExHIBIT preview, initialize `packages/AetherExHIBIT` and
set `AETHERKIRI_ENABLE_EXHIBIT=ON` when running `build_macos.sh`. The native
session handles RLD games, using the provider's software frames and save layout.

For the optional macOS CMVS preview, initialize `packages/AetherCMVS` and set
`AETHERKIRI_ENABLE_CMVS=ON` when running `build_macos.sh`. Choose a directory
recognized by the provider's game profile database. The provider keeps its
existing `savedata` directory and per-game fallback storage.

For the optional macOS KiriKiri preview, initialize `packages/AetherKrkr` and
`packages/psdfile` recursively and set `AETHERKIRI_ENABLE_KRKR2=ON` when running
`build_macos.sh`. The default preview uses the existing CPU renderer and an
owning playback thread. It reads and writes the game's `savedata` directory.
Set `BUILD_NATIVE_HOST_KIRIKIRI_METAL=ON` to try Metal presentation. The host
uses Metal for texture upload, full clears, equal-size copies between distinct
textures and transfer to Flutter's IOSurface. Other drawing operations use the
engine's software implementations. The CPU renderer remains available when
Metal initialization fails.

For the optional macOS Artemis Debug preview, use the pinned `AetherInternal`
checkout with its official macOS arm64 E-mote SDK. Set
`AETHERKIRI_ENABLE_KRKR2=ON` and `AETHERKIRI_ENABLE_ARTEMIS_RUNTIME=ON` when
running `build_macos.sh`. The standalone app exposes Artemis in Debug builds
with the registered provider. Game folders keep automatic engine selection and
the existing Artemis save path configured by the game.

The optional macOS SoftPal preview uses the pinned SoftPal provider. It
keeps the game-local `savedata/softpal` bank and imports eligible older slots
through the provider's existing migration. The preview handles game dialogs,
native file selection, window geometry, game-directed aspect modes and cursor
positioning, in-game name and stand text editors, and short HTTP(S) requests.

```sh
git submodule update --init packages/AetherSoftPal
AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=ON apps/flutter_app/build_macos.sh
python3 tests/softpal_native/make_dialog_fixture.py out/softpal-dialog
python3 tests/softpal_native/make_dialog_fixture.py out/softpal-save --case save
python3 tests/softpal_native/make_dialog_fixture.py out/softpal-editor --case editor
port=43991
python3 tests/softpal_native/make_dialog_fixture.py out/softpal-http --case http --http-url "http://127.0.0.1:$port"
dialog="$(base64 < out/softpal-dialog/data.pac | tr -d '\n')"
save="$(base64 < out/softpal-save/data.pac | tr -d '\n')"
editor="$(base64 < out/softpal-editor/data.pac | tr -d '\n')"
http="$(base64 < out/softpal-http/data.pac | tr -d '\n')"
cd apps/flutter_app
flutter test -d macos integration_test/softpal_dialog_test.dart \
  "--dart-define=AETHER_SOFTPAL_DIALOG_FIXTURE=$dialog" \
  "--dart-define=AETHER_SOFTPAL_SAVE_FIXTURE=$save" \
  "--dart-define=AETHER_SOFTPAL_EDITOR_FIXTURE=$editor" \
  "--dart-define=AETHER_SOFTPAL_HTTP_FIXTURE=$http" \
  "--dart-define=AETHER_SOFTPAL_HTTP_PORT=$port"
```

For the optional macOS Majiro preview, initialize `packages/ReMajiro` at its
pinned revision and use a current stable Rust toolchain on `PATH`. The native
player reads `scenario.arc` and sends Metal frames to Flutter. Saves and save
archives use `majiro/<game-root-sha256>/savedata` in the preview's application
storage. Build and exercise the synthetic fixture from the repository root.

```sh
git submodule update --init packages/ReMajiro
AETHERKIRI_ENABLE_MAJIRO=ON apps/flutter_app/build_macos.sh
python3 tests/majiro_native/make_playback_fixture.py out/majiro-fixture
scenario="$(base64 < out/majiro-fixture/scenario.arc | tr -d '\n')"
cd apps/flutter_app
flutter test -d macos integration_test/majiro_playback_test.dart \
  --dart-define=AETHER_EXPECT_MAJIRO=true "--dart-define=AETHER_MAJIRO_SCENARIO=$scenario"
```

For the optional EntisGLS / Cotopha preview, initialize
`packages/AetherEntisGLS`, put Bison 3.8.2 or newer on `PATH`, and set
`AETHERKIRI_ENABLE_ENTISGLS=ON` when running `build_macos.sh` or `build_ios.sh`.
The iOS build installs the provider and Lua hook dependencies for each target
and embeds `AetherEntisGLS.framework`. Import a directory with its original EntisGLS
launcher and resources, or with its `entis-launcher.xml` or `cotopha.xml`.
EntisGLS uses the existing game-local `savedata` directory and preserves
`aether.lua` resource overrides. With the opt-in build, run the asset-free
rendering and lifecycle smoke from `apps/flutter_app`. Use `-d macos` or the
iOS simulator ID.

```sh
flutter test integration_test/entisgls_playback_test.dart -d macos \
  --dart-define=AETHER_EXPECT_ENTISGLS=true
```

The [Flutter Host workflow](../../.github/workflows/flutter-host.yml) analyzes
the Dart code, runs widget tests, builds the native libraries and the app, and
runs the macOS integration test. The test uses asset-free fixtures to exercise
library import, frame delivery, pause, resume, exit and reopening. The optional
Minori fixture also covers dialogue, choices, canceling a save, confirming a
Unicode save name and resuming the saved story after reopening. To run the
base checks locally after building the app:

```sh
cd apps/flutter_app
flutter -d macos test \
  "--dart-define=AETHER_ONS_SMOKE_SCRIPT=$(base64 < ../../tests/fixtures/onscripter_smoke/0.txt | tr -d '\n')" \
  "--dart-define=AETHER_N2SYSTEM_SMOKE_PROFILE=$(base64 < ../../tests/fixtures/n2system_smoke/aether-n2system.json | tr -d '\n')" \
  "--dart-define=AETHER_N2SYSTEM_SMOKE_SCRIPT=$(base64 < ../../tests/fixtures/n2system_smoke/nss/boot.nss | tr -d '\n')" \
  integration_test/playback_test.dart
```

To include Minori, generate its fixture from the repository root and add
`--dart-define-from-file=/tmp/aether-minori-fixture.json` to the test command.

```sh
python3 tests/minori_native/make_playback_fixture.py \
  --crypto "$(brew --prefix openssl@3)/lib/libcrypto.dylib" /tmp/aether-minori-fixture.json
```

To include System 4, pass `--dart-define=AETHER_EXPECT_XSYSTEM4=true`. The
generated AIN exercises startup dialogs, saving and reopening. On a Mac with
hardware-accelerated OpenGL, also pass `--dart-define=AETHER_EXPECT_XSYSTEM4_FRAME=true`
to check delivery of a frame produced by the real System 4 renderer.
Both flags also work with `integration_test/ios_import_test.dart` on an arm64
iOS simulator built with the provider enabled.

Both import paths use the shared native detector and retain its runtime, signals
and launch-file hint. Archive imports use AetherUnzip with the existing smart
layout and keep-both conflict policy. The import dialog supports archive
passwords, progress and cancellation. It stores extracted games in the app's
Games directory. The library can store recognized games whose players are
unavailable.
Use **Manage game → Game details** to rename a game, change an eligible launch
file or manage its cover. The macOS and iOS previews discover local cover
images and store an explicitly selected PNG, JPEG or WebP image as a portable
cover in the game's `aether_config.json`. Clearing the cover suppresses
automatic discovery for that game. Editing the cover requires write access to
the game folder.

**Settings → Diagnostics → Open logs** shows recent import, launch, playback
and storage events. Filter warnings or use the export button to save a JSON
report through the system file picker. The in-game bug button shows the
selected runtime, frame size and time to first frame. **Mark issue** adds the
current playback state to the timeline. The preview keeps 240 structured
events in memory and includes their sequence numbers and timestamps in the
report. The report includes runtime IDs and error codes without game paths,
bookmarks, typed input or save contents.

**Game details → Saves** on macOS and iOS exports a portable ZIP and restores
a ZIP made by either preview or Godot. The system file picker can use a local
folder or a location such as iCloud Drive. Restore validates the selected
game and archive, preserves unrelated slots, and keeps the pre-restore saves
available through **Export previous saves**. The **iCloud Drive** menu
remembers an authorized backup folder and can upload or download the same
`<game-name>-<hash>/saves.zip` used by Godot.

On iOS, a device build with iCloud Documents can also enable **Automatic iCloud
sync** under **Game details → Saves** for supported native games inside the app's
`Documents/Games` folder. This uses the same `saves.icloud_auto_sync` game flag
and `Documents/Games/<game-folder-name>/savedata` cloud directory as Godot.
Before launch it downloads an existing cloud bank or initializes one from the
local saves. During play it checks for changes, flushes on backgrounding and
checks again after the native engine closes.

For a signed test build, associate the preview App ID with the desired iCloud
Documents container and use a provisioning profile that grants that container.
Set these Runner build settings in Xcode or an override `.xcconfig` loaded via
`XCODE_XCCONFIG_FILE` when running `build_ios.sh`:

```xcconfig
AETHER_SAVE_CLOUD_CONTAINER = iCloud.your.registered.container
AETHER_SAVE_SYNC_ENTITLEMENTS = Runner/AutomaticSaveSync.entitlements
```

Use the same authorized container as Godot to test cross-host sync. The default
preview signing configuration leaves the automatic switch unavailable. Local
contracts use a temporary container to verify save exchange and rollback.

**Videos** on macOS and iOS opens the system picker for a video file or
folder. The preview remembers imported locations and supports folder
browsing and recursive search. On iOS it also scans the app's `Video`
folder in Files. Removing a catalog entry leaves the original file in place.
Both Apple hosts use the standalone native FFmpeg session for video, audio,
seeking and automatic resume. The playback menu supports embedded text tracks
and matching SRT, WebVTT, ASS and SSA sidecars in an accessible video folder.
Sidecars take precedence over the default embedded track.

**Flash** on macOS and iOS has a separate catalog for imported SWF files and
folders. The iOS host also discovers SWF files in the app's `Flash` folder in
Files. Removing a Flash catalog entry keeps the SWF on disk.
Both hosts play SWF files with sound, pause and restart. The player accepts
hardware keyboard and pointer input, and treats the primary touch as a left
click on iOS. Open the gamepad button in the iOS player for on-screen arrows,
action keys and the system keyboard. Text is sent to the game when submitted.
Folder imports use the writable `savedata/flash` bank beside
the SWF. File-only imports can use the app's save bank when the movie folder
is unwritable.

Playback on additional platforms, the remaining Godot
settings and GPU shared frames are tracked in
[the migration plan](https://github.com/AetherKiri/Aether/issues/596).
