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

NeXAS uses the pinned optional native provider. With access to that package,
initialize `packages/AetherNeXAS` and set `AETHERKIRI_ENABLE_NEXAS=ON` when running
`build_macos.sh`, `build_ios.sh` or `build_android.sh`. The library uses the existing
provider probe and the player handles the provider's movie requests. The
preview builds leave this option off by default.

The Android build verifies the linked provider in the final APK when NeXAS is
enabled. To check a macOS application or an iPhoneOS IPA, run
`python3 .github/scripts/verify-nexas-release.py --flutter <package>` from the
repository root.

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

Flutter iOS can enable CatSystem2 with the official iPhone arm64 or Intel
simulator SDK archive. The simulator build includes KiriKiri in both slices
and registers CatSystem2 in the Intel slice. Its slots and settings stay in the
game's `savedata` directory. The player handles its confirmation, text input
and configuration forms.

```sh
packages/AetherInternal/tools/install_emote_sdk.sh --platform apple
AETHERKIRI_ENABLE_CATSYSTEM2=ON apps/flutter_app/build_ios.sh --simulator --debug
```

On an arm64 simulator, run the same CatSystem2 fixture with
`--dart-define=AETHER_EXPECT_CATSYSTEM2_FALLBACK=true` to check the unavailable
game and its existing save, along with the packaged KiriKiri provider.

Flutter iOS can opt in to the pinned Artemis provider with KiriKiri.

```sh
packages/AetherInternal/tools/install_emote_sdk.sh --platform apple
AETHERKIRI_ENABLE_ARTEMIS_RUNTIME=ON apps/flutter_app/build_ios.sh --simulator --debug
```

The official E-mote SDK is available to the iPhoneOS arm64 and Intel simulator
slices. The arm64 simulator includes the Artemis interpreter and the Metal
Cubism host. Use `--release` without `--simulator` for an iPhoneOS build.

Flutter iOS can opt in to ADVHD with Metal rendering and the shared audio
and movie host.

```sh
packages/AetherInternal/tools/install_emote_sdk.sh --platform apple
AETHERKIRI_ENABLE_ADVHD=ON apps/flutter_app/build_ios.sh --simulator --debug
```

The iPhoneOS arm64 and Intel simulator slices use the official E-mote SDK.
The arm64 simulator slice uses the pinned KiriKiri MotionPlayer backend.
The provider writes to the game's `savedata` folder and imports a matching
original save bank when it is available in the same app's Documents folder.

### Linux x86_64 preview

The GTK desktop runner imports local ONScripterYuri folders. It displays the
shared native runtime's RGBA frame and forwards mouse and keyboard input.
Library settings are stored under `${XDG_DATA_HOME:-$HOME/.local/share}/aether-flutter`
and ONS slots use the game's existing `savedata` directory.

Install Flutter 3.41.6 or newer, CMake 3.28 or newer, Ninja and the Linux
development libraries. The commands below build the standalone ONS runner on
Debian 13.

```sh
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev g++ \
  nlohmann-json3-dev libspdlog-dev libsdl2-dev libsdl2-image-dev \
  libsdl2-mixer-dev libsdl2-ttf-dev libbz2-dev libjpeg-dev liblua5.4-dev
git submodule update --init packages/AetherONScripterYuri
apps/flutter_app/build_linux.sh
apps/flutter_app/build/linux/x64/release/bundle/aether_player
```

Run the desktop smoke with an x86_64 Linux graphical session.

```sh
apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && flutter test -d linux integration_test/linux_playback_test.dart)
```

KiriKiri's standalone CPU player is available as a Linux x86-64 opt-in.
Install `patchelf`, use a bootstrapped vcpkg checkout, and initialize the
public engine and PSD parser submodules.

```sh
git submodule update --init --recursive packages/AetherKrkr packages/psdfile
VCPKG_ROOT=/path/to/vcpkg AETHERKIRI_ENABLE_KRKR2=ON apps/flutter_app/build_linux.sh
```

On a fresh Linux host, the vcpkg manifest also needs the normal Linux C/C++
build tools including Git, pkg-config, Python 3, zip, unzip, and NASM.
To reuse an existing Linux Godot vcpkg installation, set
`AETHER_LINUX_KIRIKIRI_VCPKG_INSTALLED` to its `vcpkg_installed` directory.
The Flutter bundle copies the required libraries and notices, so playback
can run after that dependency directory is moved.

Import the game folder or select a local XP3 archive. The pinned engine
continues to read and write its original game-local `savedata` directory.
Run the existing integration test against the optional debug player.

```sh
AETHERKIRI_ENABLE_KRKR2=ON apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && AETHERKIRI_ENABLE_KRKR2=ON flutter test -d linux \
  --dart-define=AETHER_EXPECT_KIRIKIRI=true integration_test/kirikiri_playback_test.dart)
```

AliceSoft System 1–3 is available as an opt-in. Include its pinned YMFM
dependency and enable the provider when building.

```sh
git submodule update --init --recursive packages/AetherSystem3
AETHERKIRI_ENABLE_SYSTEM3=ON apps/flutter_app/build_linux.sh
```

System 1–3 uses the same per-game slot directory under `savedata/system3`
as the other native hosts. Run the AliceSoft test with the provider enabled.

```sh
AETHERKIRI_ENABLE_SYSTEM3=ON apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && flutter test -d linux --dart-define=AETHER_EXPECT_SYSTEM3=true integration_test/linux_alice_playback_test.dart)
```

System 3.5/3.9 is also opt-in. It uses the same game-local slot directory under
`savedata/xsystem35` as the other native hosts. Install the Linux development
libraries and initialize its pinned package.

```sh
sudo apt install libfreetype-dev libwebp-dev libuchardet-dev
git submodule update --init packages/AetherSystem35
AETHERKIRI_ENABLE_XSYSTEM35=ON apps/flutter_app/build_linux.sh
```

Run the System 3.5/3.9 playback test with its provider enabled.

```sh
AETHERKIRI_ENABLE_XSYSTEM35=ON apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && flutter test -d linux --dart-define=AETHER_EXPECT_XSYSTEM35=true integration_test/linux_alice_playback_test.dart)
```

System 4 is opt-in and uses the embedded xsystem4 renderer through EGL and OpenGL
ES 3. Its dialogs use the Flutter player and its slots stay under
`savedata/xsystem4` in the game folder.

```sh
sudo apt install libsndfile1-dev libcglm-dev libffi-dev libavcodec-dev \
  libavformat-dev libavutil-dev libswresample-dev libswscale-dev \
  libturbojpeg0-dev libuchardet-dev libpng-dev libwebp-dev zlib1g-dev \
  libegl-dev libgles-dev bison flex
git submodule update --init packages/AetherSystem4
AETHERKIRI_ENABLE_XSYSTEM4=ON apps/flutter_app/build_linux.sh
```

Build the debug provider and run its dialog, frame and save smoke.

```sh
AETHERKIRI_ENABLE_XSYSTEM4=ON apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && flutter test -d linux --dart-define=AETHER_EXPECT_XSYSTEM4=true \
  --dart-define=AETHER_EXPECT_XSYSTEM4_FRAME=true integration_test/linux_system4_playback_test.dart)
```

To check the unavailable notice, build with `AETHERKIRI_ENABLE_XSYSTEM4=OFF`
and run the same test file without the two Dart defines.

BGI/Ethornell is opt-in and uses the pinned AetherInternal package. It uses
the shared movie and audio playback and writes to the existing game-local
`savedata/BGI.gdb` when the game directory is writable. The provider also uses
the existing Godot user data directory for legacy slot imports and read-only
game storage.

```sh
sudo apt install libboost-locale-dev libfreetype-dev zlib1g-dev libzstd-dev \
  libssl-dev liblzma-dev libopenal-dev libavcodec-dev libavformat-dev \
  libavutil-dev libswresample-dev libswscale-dev
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_BGI=ON apps/flutter_app/build_linux.sh
```

WA2 is opt-in. It uses the distribution FFmpeg and OpenAL libraries for
movies, SDL2_mixer for game audio, and the existing game-local
`savedata/wa2/sysflags.bin` for system flags.

```sh
sudo apt install libavcodec-dev libavformat-dev libavutil-dev libswresample-dev \
  libswscale-dev libopenal-dev libssl-dev
git submodule update --init packages/AetherLeafTtt
AETHERKIRI_ENABLE_WA2=ON apps/flutter_app/build_linux.sh
```

Install the `ffmpeg` command to generate the original ASF from the WA2 test
instructions below. Build the debug native host with
`AETHERKIRI_ENABLE_WA2=ON apps/flutter_app/build_linux.sh --debug --native-only`
and select `-d linux` in the Flutter test command.

Minori is opt-in and reuses the same media libraries. Its dialogue and choices
appear in the Flutter player and its slots stay under `savedata/minori/save`
in the game folder. Use a Rust toolchain with Cargo and support for integer
`is_multiple_of`, available from Rust 1.87. The Linux smoke uses Rust 1.99.

```sh
git submodule update --init packages/AetherMinori
AETHERKIRI_ENABLE_MINORI=ON apps/flutter_app/build_linux.sh
```

To include a movie in the Linux playback smoke, generate an original AVI and
use it with the repository's Minori fixture generator.

```sh
ffmpeg -f lavfi -i color=0x42b785:s=160x120:r=24 -t 9 \
  -c:v mpeg4 /tmp/aether-minori-teaser.avi
python3 tests/minori_native/make_playback_fixture.py \
  --crypto /usr/lib/x86_64-linux-gnu/libcrypto.so \
  --movie /tmp/aether-minori-teaser.avi /tmp/aether-minori-fixture.json
AETHERKIRI_ENABLE_MINORI=ON apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && flutter test -d linux \
  --dart-define-from-file=/tmp/aether-minori-fixture.json \
  integration_test/minori_playback_test.dart)
```

SoftPal is opt-in on Linux x86-64 with access to the pinned SoftPal package.
The player uses the distribution SDL2_mixer, FFmpeg and OpenAL libraries,
the shared name and stand editors, and GTK file dialogs. Saves stay under
`savedata/softpal` in the game folder. Script HTTP uses the distribution's
libcurl. Pointer warping is available on X11.

```sh
sudo apt install libboost-locale-dev libfreetype-dev libpng-dev libbz2-dev \
  libzstd-dev zlib1g-dev libssl-dev libcurl4-openssl-dev libavcodec-dev \
  libavformat-dev libavutil-dev libswresample-dev libswscale-dev libopenal-dev
git submodule update --init packages/AetherSoftPal
AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=ON apps/flutter_app/build_linux.sh
```

SystemNNN is opt-in. It uses SDL for game rendering and the shared FFmpeg
and OpenAL movie host. The PC player reuses the game's existing `sav` directory,
including case variants such as `SaV`.

```sh
sudo apt install libpng-dev libavcodec-dev libavformat-dev libavutil-dev \
  libswresample-dev libswscale-dev libopenal-dev
git submodule update --init packages/AetherSystemNNN
AETHERKIRI_ENABLE_SYSTEMNNN=ON apps/flutter_app/build_linux.sh
```

The Linux smoke includes the original startup movie, desktop input, and a PC
quicksave and quickload.

```sh
AETHERKIRI_ENABLE_SYSTEMNNN=ON apps/flutter_app/build_linux.sh --debug --native-only
(cd apps/flutter_app && flutter test -d linux \
  --dart-define=AETHER_EXPECT_SYSTEMNNN=true integration_test/linux_systemnnn_playback_test.dart)
```

RFVP is opt-in for FVP folders containing an HCB script. It uses the pinned
software renderer and keeps slots in the existing game-local `savedata/rfvp`
bank. Install a current stable Rust toolchain with Cargo and the ALSA
development library.

```sh
sudo apt install libasound2-dev
git submodule update --init packages/rfvp
AETHERKIRI_ENABLE_RFVP=ON apps/flutter_app/build_linux.sh
```

RFVP bundles include provider, Cargo target dependency and Rust standard
library notices in `licenses/providers/rfvp`.

N2System is opt-in. It uses the .NET 10 SDK at build time, FreeType and OpenAL
development libraries, and the FFmpeg 8.1 shared library ABI. At playback it
uses the host's FreeType, OpenAL and Vulkan libraries. An FFmpeg 8.1 prefix can
be supplied separately when the distribution provides an older version for
WA2, Minori or SystemNNN.

```sh
git submodule update --init packages/AetherN2System
AETHERKIRI_ENABLE_N2SYSTEM=ON AETHERKIRI_N2SYSTEM_FFMPEG_ROOT=/opt/ffmpeg-8.1 \
  apps/flutter_app/build_linux.sh
```

Omit `AETHERKIRI_N2SYSTEM_FFMPEG_ROOT` when pkg-config already resolves FFmpeg
8.1. The Linux bundle stages the NativeAOT image, FFmpeg libraries, fonts and
notices under `lib/n2system-runtime`. Keep the matching FFmpeg notices in
`share/licenses/ffmpeg` inside a custom prefix to include them in the bundle.
Existing checkpoints remain in the game's `savedata/AetherN2System` directory.

To test a local N2System revision, set `AETHERKIRI_N2SYSTEM_DIR` to its
absolute path when running the macOS, iOS, Android or Linux build script. The
scripts use the pinned `packages/AetherN2System` checkout by default.

EntisGLS / Cotopha is opt-in. It uses the pinned provider's SDL3/OpenGL
renderer and keeps its saves in the game's existing `savedata` directory.

```sh
sudo apt install bison libboost-locale-dev libegl-dev libfreetype-dev \
  libglu1-mesa-dev libglx-dev liblua5.4-dev libonig-dev libssl-dev libzstd-dev
git submodule update --init packages/AetherEntisGLS
AETHERKIRI_ENABLE_ENTISGLS=ON apps/flutter_app/build_linux.sh
```

The bundle includes the original provider notices in `licenses/providers/entisgls`.

Ren’Py is opt-in with the prepared Linux x86_64 Ren’Py 8.5.3 SDK.
The dedicated player requires an X11 display with GLX. On a Wayland desktop,
it can run under XWayland by starting Aether with `GDK_BACKEND=x11`.
The library can still import and identify Ren’Py projects when playback is
unavailable. The player keeps an existing project `savedata` bank. When a
project has no local saves, it brings forward the complete Godot bank,
including the signing keys. Read-only projects use a writable per-game bank.

```sh
sudo apt install libx11-dev libgl1 libssl-dev
renpy_sdk="$(python3 tools/prepare_renpy_runtime.py linux --arch x86_64)"
AETHER_RENPY_SDK="$renpy_sdk" apps/flutter_app/build_linux.sh
```

#### Linux Flash playback

The Linux Flash tab can import a SWF file or a folder without moving the
original files. The optional Ruffle player uses the same local
`savedata/flash` bank as Godot and can read legacy SharedObjects from the old
Godot user directory. The first Flutter catalog can browse the existing Godot
Flash sources. Subsequent catalog edits are stored independently.

Enable playback with stable Rust, Java 17 or newer, SDL2 development libraries,
and a working Vulkan driver:

```sh
git submodule update --init packages/ruffle
AETHERKIRI_ENABLE_FLASH=ON apps/flutter_app/build_linux.sh
```

Building again without the option keeps the Flash catalog available and omits
the renderer from the package.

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

#### Optional iOS Share Sheet Action

The Flutter iOS preview accepts **Open In** from Files in its standard build.
To add **Send to Aether Visual Novels** to the Share Sheet, set the registered
App Group when running the standard build in a signing-specific checkout:

```sh
AETHER_IOS_GAME_IMPORT_GROUP=group.org.example.aether.game-import \
AETHER_IOS_GAME_IMPORT_BUNDLE_ID=org.example.aether \
apps/flutter_app/build_ios.sh --release
```

The bundle ID override is optional. For a device build, register the host and
extension App IDs (`org.example.aether` and `org.example.aether.GameImport`
in the example) with the same Apple Developer team and App Group. Use
automatic signing or choose a provisioning profile for each target. To
include host entitlements supplied through an xcconfig, such as iCloud
Documents, set `AETHER_IOS_GAME_IMPORT_HOST_ENTITLEMENTS` to the entitlements
file. The build stages the extension into the local Runner project and
updates its Info.plist, so subsequent Xcode builds in that checkout also
include the extension.

After using the Action, open or return to Aether. The library processes
the shared items through the same registration flow as Files handoffs.

### Android playback preview

Use Flutter 3.41.6, Java 17 or newer, CMake, Ninja and the Android SDK with
platform 36 and NDK `28.2.13676358`. Run these commands from the repository root.

```sh
python3 .github/scripts/bootstrap-ci-vcpkg.py .devtools/vcpkg
git submodule update --init --recursive packages/AetherUnzip
git submodule update --init packages/AetherONScripterYuri
git submodule update --init --recursive packages/AetherSystem3
git submodule update --init packages/AetherSystem35
(cd apps/flutter_app && flutter pub get --enforce-lockfile)
apps/flutter_app/build_android.sh --debug --no-pub
```

Set `ANDROID_HOME` to the SDK directory. The build stages one ABI per APK,
`arm64-v8a` by default. Set `AETHER_ANDROID_ABI=x86_64` to target an x86-64
emulator. Native libraries and assets are staged together under
`build/aether_android/<abi>/<mode>` in the Flutter app. For a direct Flutter
build after `--native-only`, match the staged ABI and mode, for example
`flutter build apk --release --target-platform android-x64` for an x86-64
Release stage. The Android Flutter preview runs ONScripterYuri, AliceSoft System 1–3
and System 3.5/3.9 via the shared native session. Its provider list comes from
the libraries packaged in the APK. Set `AETHERKIRI_ENABLE_ONSCRIPTER`,
`AETHERKIRI_ENABLE_SYSTEM3`, or `AETHERKIRI_ENABLE_XSYSTEM35` to `OFF` to omit
that provider. The shared detector still recognizes game folders and reports
missing providers. TyranoScript runs in the Android system WebView and supports
unpacked HTML projects and Electron `app.asar` packages.

Use the game's details to export a ZIP of its saves or restore one through
Android's system file picker. The previous local save backup remains
available from the game details after a restore replaces existing files.

**Import** opens Android's folder picker and copies the selected tree into the
app's private library. Games reopen from this copy after a restart. ONS saves
use `savedata` inside the copy. AliceSoft uses the `savedata/system3` and
`savedata/xsystem35` banks. TyranoScript keeps its saves in
`savedata/tyranoscript/local_storage.json`. Clearing the runtime cache removes
prepared ASAR resources and keeps the save file. Selecting the same source
again keeps its existing local files and saves. The app keeps the source folder intact.

The Videos tab imports a video or folder through Android Files. It uses the
shared native video player for decoding, subtitles, and playback progress.
Set `BUILD_NATIVE_HOST_MOVIES=OFF` for a catalog-only build when the selected
game Providers do not need movie playback.

From the Godot Android app, open **Settings → Storage → Export media records**
and save the JSON backup in Files. In Flutter, use **Import → Import media
backup** in either the Videos or Flash tab and select the exported file. One
backup loads the records for both tabs. Android, iOS, and macOS can also use
**Import legacy records** to select a folder with the original Godot metadata
files. For media outside the current app's authorized locations, use ordinary
file or folder import to select the original location again. The backup carries
library records, hidden entries and playback progress.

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

RFVP is opt-in for Android FVP games containing an HCB script. The player uses
the native software renderer and writes to the imported game's `savedata/rfvp`
bank. The APK packages the provider, Rust standard library and target Cargo
dependency notices under `assets/licenses/rfvp`. Its private Android library
keeps RFVP's bundled Oboe isolated from the other native players.

```sh
git submodule update --init packages/rfvp
rustup target add aarch64-linux-android
AETHERKIRI_ENABLE_RFVP=ON apps/flutter_app/build_android.sh --debug
```

For x86-64, install `x86_64-linux-android` and set `AETHER_ANDROID_ABI=x86_64`.

The Android N2System preview is opt-in and requires arm64 with Vulkan.
Build on macOS or Linux with the .NET 10 SDK. The first build downloads
the checksum-pinned Veldrid source and builds the Android Vulkan loader fix.
The APK includes the NativeAOT host, OpenAL, FreeType and FFmpeg, along with
Veldrid's MIT license.
[Veldrid source](https://github.com/veldrid2/veldrid2/tree/d07d54f013203b1d9eb5b0af951e30c20c5d970a)

```sh
git submodule update --init packages/AetherN2System
AETHERKIRI_ENABLE_N2SYSTEM=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Import an N2System folder through Android's picker. Native NSS saves use
the copied game's `savedata/AetherN2System` bank. The focused fixture checks
rendered frames, touch input and reopening its NSS slot from the library.
Use a disposable emulator because Flutter's integration runner uninstalls
the app after the test.

```sh
cd apps/flutter_app
flutter -d emulator-5554 test integration_test/android_playback_test.dart \
  --name 'Android N2System' \
  "--dart-define=AETHER_N2SYSTEM_SAVE_SCRIPT=$(base64 < ../../tests/fixtures/n2system_smoke/nss/persistent.nss | tr -d '\n')"
```

The Android KiriKiri preview uses the original KiriKiri2 runtime and CPU
renderer. Install Bison 3.7.4 or newer and Python 3 for the TJS parser
build, then initialize both packages and enable the provider.

```sh
git submodule update --init --recursive packages/AetherKrkr packages/psdfile
AETHERKIRI_ENABLE_KRKR2=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Use **Import** to add a game folder containing `startup.tjs`. Android Flutter copies
the folder to the private library, and KiriKiri uses that copy's `savedata`
directory. Default builds recognize the same folders and report playback
unavailable.

The Android EntisGLS / Cotopha preview is opt-in. Put Bison 3.8.2 or newer
and Python 3 on `PATH`, then initialize the runtime and build the APK.

```sh
git submodule update --init packages/AetherEntisGLS
AETHERKIRI_ENABLE_ENTISGLS=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Import a game with its original launcher and resources or an
`entis-launcher.xml` or `cotopha.xml`. The embedded renderer uses Flutter's
game surface. Saves stay in the imported copy's `savedata` directory, and the
provider applies `aether.lua` resource overrides. Setting
`AETHERKIRI_ENABLE_ENTISGLS=OFF` removes the provider and restores the existing
detector fallback for these folders.

The APK includes the EntisGLS SDK and its dependencies' notices under
`assets/licenses/entisgls`. EntisGLS is copyright © 1998–2025 Leshade Entis,
Entis soft. Portions of this software are copyright © 2026 The FreeType Project.

Run the focused library playback test on a disposable emulator because the
Flutter runner removes the preview app after the test. Pass
`--dart-define=AETHER_EXPECT_ENTISGLS=false` for a build with both EntisGLS and
KiriKiri off to check the unavailable fallback route.

```sh
cd apps/flutter_app
flutter -d emulator-5554 test integration_test/android_playback_test.dart \
  --name 'Android EntisGLS' --dart-define=AETHER_EXPECT_ENTISGLS=true
```

The Android Majiro preview is opt-in. It uses the pinned ReMajiro provider
with offscreen rendering and requires Android 8.0 (API 26) or newer. The app's
minimum Android version remains API 24. Without a registered Majiro provider,
a folder containing only `scenario.arc` follows the KiriKiri fallback and
reports that playback is unavailable when KiriKiri is also disabled.

```sh
git submodule update --init packages/ReMajiro packages/AetherUnzip
rustup target add aarch64-linux-android
AETHERKIRI_ENABLE_MAJIRO=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Use `x86_64-linux-android` with `AETHER_ANDROID_ABI=x86_64` for an x86-64 build.
For OpenSL ES testing, use `AETHERKIRI_MAJIRO_ANDROID_OPENSL=ON` and set
`AETHERKIRI_MAJIRO_DIR` to a ReMajiro checkout with the `android-oboe` feature.
This builds an alternative provider against API 24 and verifies its native
dependencies when packaging. The default build uses AAudio at API 26.

Majiro uses the shared managed save location under
`majiro/<game-id-sha256>/savedata` in the app's files directory. This preview
handles engine messages and supported settings forms. Desktop window controls,
custom cursor images, local manuals, screenshots, save thumbnails, and
external file dialogs have no Android presentation.
ReMajiro and native dependency notices are packaged under
`assets/licenses/majiro`.

The Android ExHIBIT preview is opt-in and uses the pinned ExHIBIT provider
with the original RLD probe and save format.

```sh
git submodule update --init packages/AetherExHIBIT
AETHERKIRI_ENABLE_EXHIBIT=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Import a folder containing `ExHIBIT.ini` and the original RLD scripts and
resources. The provider writes saves under `savedata` in the imported
copy. The player renders the original frames, uses SDL2/Vorbis for game
audio and plays in-game movies through the shared FFmpeg/OpenAL host.
Game prompts appear in Flutter, and shortcut profiles can be imported or
exported through Android Files. The embedded player retains its window
mode and has no dedicated desktop display settings or screenshot service.
Third-party notices are bundled under `assets/licenses/exhibit`.

The default APK still recognizes ExHIBIT folders and reports that playback
is unavailable. The synthetic `integration_test/exhibit_playback_test.dart`
can run against either build with `AETHER_EXPECT_EXHIBIT` set to match.

The Android SiglusEngine preview is opt-in. It uses the pinned Rust VM,
offscreen WGPU frames and the shared OpenAL output. It embeds the app's
OFL-licensed CJK fallback font in the runtime. Install the Rust target for
the APK and initialize both source packages.

```sh
git submodule update --init packages/AetherSiglus packages/AetherKrkr
rustup target add aarch64-linux-android
AETHERKIRI_ENABLE_SIGLUS=ON apps/flutter_app/build_android.sh --debug --no-pub
```

For x86-64, install `x86_64-linux-android` and set `AETHER_ANDROID_ABI=x86_64`.
Import a game with `Gameexe.ini` or `Gameexe.dat` and its original resources.
Saves use the game's `savedata` or `save_chs` directory inside the imported
copy. Android Files saves PNG or BMP captures and opens BMP captures with
Siglus metadata. The sharing dialog lets you edit the game-supplied text
and optionally attach the game frame before opening the Android sharesheet.
Its **Save screenshot…** action writes the preview as a PNG through Android
Files and keeps the sharing dialog open.
The gamepad dialog edits 32 button bindings. Connected controllers and the
on-screen gamepad send raw buttons and their configured keyboard bindings.
Siglus fullscreen requests use Android's immersive display mode. HTTP and
HTTPS links open in a browser when one is available.
The default APK recognizes SiglusEngine folders and reports that playback
is unavailable. Rust and native notices are bundled under
`assets/licenses/siglus`.

The Android SoftPal preview uses the pinned provider, the existing
`savedata/softpal` bank, SDL2_mixer audio, and the shared movie player.
Enable it with access to the SoftPal package.

```sh
git submodule update --init packages/AetherSoftPal
AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=ON apps/flutter_app/build_android.sh --debug --no-pub
```

The player supports the in-game name and stand editors. Android Files stages
the selected document for the engine's native read or write, and the player
copies engine writes back to a document chosen for export. Android's network
policy applies to script HTTP requests. A build with SoftPal disabled keeps
the existing automatic fallback. The opt-in APK bundles the dependency
notices in `assets/licenses/softpal`.

The Android CMVS preview is opt-in. On Android 8.0 or newer it loads the
pinned CPU renderer and the provider's native AAudio output. The base APK
keeps the Android 7.0 minimum. CMVS detection still works when the provider
is disabled or the Android version is too old to load it.

```sh
git submodule update --init packages/AetherCMVS
rustup target add aarch64-linux-android
AETHERKIRI_ENABLE_CMVS=ON apps/flutter_app/build_android.sh --debug --no-pub
```

The provider uses each game's original profile matching and preserves its
`savedata` folder, including `saveNNN.dat`, `system.dat` and `cmvs.cfg`.
Legacy per-game saves migrate using the provider's existing rules.
The opt-in APK bundles the dependency notices in `assets/licenses/cmvs`.

The Android MAGES. preview is opt-in. It runs the embedded Impacto provider
with OpenGL ES 3.0 and the existing Flutter texture player. Profiles,
`gamedefinitions.lua`, and the engine resource tree come from the pinned
AetherMAGES package. The save bank uses `savedata/mages/saves/<profile>`.
Game detection continues to identify MAGES. installations when playback is
unavailable.

```sh
git submodule update --init packages/AetherMAGES packages/AetherKrkr packages/AetherUnzip
AETHERKIRI_ENABLE_MAGES=ON apps/flutter_app/build_android.sh --debug --no-pub
```

The Android Ren’Py preview is opt-in and supports Ren’Py 8 projects on
Android 8 or newer. Prepare the native SDK variant with Python 3.12 before
building. Substitute `x86_64` for `arm64` and set `AETHER_ANDROID_ABI=x86_64`
when targeting an x86-64 emulator.

```sh
renpy_sdk="$(python3 tools/prepare_renpy_runtime.py android --android-flutter \
  --arch arm64 --ndk "$ANDROID_HOME/ndk/28.2.13676358" | tail -n 1)"
AETHER_RENPY_RUNTIME_DIR="$renpy_sdk" apps/flutter_app/build_android.sh --debug --no-pub
```

Use **Import** to add a game folder containing its Ren’Py scripts. The game
runs in a dedicated native SDL window. Android Back returns to the Flutter
library after confirmation. Saves stay in the imported copy's `savedata`
directory. Builds without the SDK still detect and import Ren’Py games.

The Android Flash preview is opt-in. Install Rust's Android target for the
APK ABI, initialize Ruffle, and enable Flash before building.

```sh
rustup target add aarch64-linux-android
git submodule update --init packages/ruffle
AETHERKIRI_ENABLE_FLASH=ON apps/flutter_app/build_android.sh --debug --no-pub
```

The Flash library accepts individual SWFs and folders through Android's
system picker. It reopens the private library copy after a restart.
SharedObjects use the copied movie folder's `savedata/flash` bank.

The Android CatSystem2 preview is opt-in on arm64-v8a. It uses the pinned
KiriKiri build and the official Android E-mote SDK. Import a CatSystem2 game
folder through Android Files. The imported copy uses the game's `savedata`
directory for story slots, global state and configuration.

```sh
git submodule update --init --recursive packages/AetherKrkr packages/psdfile packages/AetherInternal packages/AetherUnzip
bash packages/AetherInternal/tools/install_emote_sdk.sh --platform android
AETHERKIRI_ENABLE_CATSYSTEM2=ON apps/flutter_app/build_android.sh --debug --no-pub
```

The Android Artemis preview is opt-in. It uses the pinned AetherInternal and
KiriKiri packages on arm64-v8a and x86_64. The arm64-v8a build uses the official
Android E-mote SDK. The x86_64 build supports Artemis CPU playback. Import an
Artemis project folder through Android Files to keep saves in the imported
copy at the path configured by the game.

```sh
git submodule update --init --recursive packages/AetherKrkr packages/psdfile packages/AetherInternal packages/AetherUnzip
bash packages/AetherInternal/tools/install_emote_sdk.sh --platform android
AETHERKIRI_ENABLE_ARTEMIS_RUNTIME=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Set `BUILD_NATIVE_HOST_ANDROID_ARTEMIS_GLES=ON` to enable experimental Cubism
rendering and authored Artemis fragment shaders. Shader support includes
named textures and uniform arrays for explicit Artemis launches and automatic
selection of Artemis from the KiriKiri route.

Set `AETHER_ANDROID_ABI=x86_64` to build the Intel APK. The E-mote SDK installation
step applies to arm64-v8a builds.

The Android ADV Player HD preview is opt-in for arm64-v8a. It uses the pinned
AetherInternal provider, the official Android E-mote SDK, EGL rendering and
native audio and movies. Import the game folder through Android Files to
keep portable `savedata` with the imported game.

```sh
git submodule update --init packages/AetherInternal packages/AetherUnzip
bash packages/AetherInternal/tools/install_emote_sdk.sh --platform android
AETHERKIRI_ENABLE_ADVHD=ON apps/flutter_app/build_android.sh --debug --no-pub
```

The Android YU-RIS preview is opt-in and uses the pinned AetherInternal
provider. Import a YU-RIS project folder through Android Files. The shared
host reads YPF assets, plays native audio and movies, and writes YU-RIS
saves to `savedata` in the imported copy. The Android player keeps the game
inside the app window and supports the main window caption and immersive mode.
Secondary windows and desktop tray controls are unavailable.

```sh
git submodule update --init packages/AetherInternal packages/AetherUnzip
AETHERKIRI_ENABLE_YURIS=ON apps/flutter_app/build_android.sh --debug --no-pub
```

Set `AETHERKIRI_ENABLE_FLASH=ON` alongside `AETHERKIRI_ENABLE_YURIS=ON` to
render embedded Flash and play its audio. Enable the Rust target and Ruffle
checkout as for the Flash library build above. The runtime receives an
unavailable playback result when Flash is omitted from the package.

To enable the optional E-mote model renderer in an arm64-v8a build, install
the official Android SDK archive before building.

```sh
bash packages/AetherInternal/tools/install_emote_sdk.sh --platform android
```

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
writable game folder or archive with **Import**, then select it in **Games**. The preview
keeps its own library along with the Cards/List view and recent play history.
**Settings → Interface** saves the theme, background effects and language
preference. Both AliceSoft providers use the same game-local
`savedata` root as Godot. ONS prefers its game-local saves and can fall back
to the preview app's sandbox. N2System bundles its NativeAOT runtime and
media libraries and uses the same game-local save path as Godot,
`savedata/AetherN2System`. SystemNNN reads and writes its existing `sav`
directory, including existing case variants. On both Apple platforms the
fixture exercises its startup movie, pause and resume, and PC quicksave
and quickload. Use a game copy for compatibility testing.

The optional macOS and iOS MAGES. player runs Impacto with a Metal renderer and the same
`savedata/mages/saves/<profile>` save bank as Godot. Install Xcode’s Metal
Toolchain component and use CMake 4.4.3 or newer for the pinned avcpp
dependency. Make the `glslang` and `spirv-cross` command-line
tools available on `PATH` or in your vcpkg installation.

```sh
git submodule update --init packages/AetherMAGES packages/AetherKrkr
AETHERKIRI_ENABLE_MAGES=ON apps/flutter_app/build_macos.sh
AETHERKIRI_ENABLE_MAGES=ON apps/flutter_app/build_ios.sh --simulator
```

The build bundles the pinned Impacto library and engine data. The iOS script
installs the host shader tools and links Impacto into the native framework.
The app lists MAGES. playback when its Metal device and engine data are available.

The optional SiglusEngine player for macOS and iOS uses the pinned Siglus VM and its
offscreen WGPU renderer. Apple hosts present completed IOSurface-backed Metal
frames and read pixels back for captures or when Metal sharing is unavailable.
Set `SIGLUS_SHARED_METAL=0` to use the raw-frame path. The engine keeps its
existing game-local `savedata` or `save_chs` directory, which the library’s
save transfer also uses.

```sh
git submodule update --init packages/AetherSiglus packages/AetherKrkr
AETHERKIRI_ENABLE_SIGLUS=ON apps/flutter_app/build_macos.sh
```

For iOS, install the stable Rust target for the SDK you are building and run
`AETHERKIRI_ENABLE_SIGLUS=ON apps/flutter_app/build_ios.sh`. The device build
uses `aarch64-apple-ios`. A `--simulator` build uses both
`aarch64-apple-ios-sim` and `x86_64-apple-ios`. The iOS player handles touch
and keyboard input. Siglus capture file, tweet and controller configuration
dialogs return cancellation on iOS.

The iOS smoke test uses an original scripted choice, then closes the game,
loads its first save and advances with the keyboard.

```sh
fixture="$(mktemp -d)/siglus-smoke"
python3 tests/fixtures/siglus_smoke/make_fixture.py "$fixture"
cd apps/flutter_app
flutter test -d "${SIMULATOR_UDID:?Set the booted simulator UUID}" \
  "--dart-define=AETHER_SIGLUS_CONFIG=$(base64 < "$fixture/Gameexe.ini" | tr -d '\n')" \
  "--dart-define=AETHER_SIGLUS_SCENE=$(base64 < "$fixture/Scene.pck" | tr -d '\n')" \
  integration_test/siglus_playback_test.dart
```

Use `--dart-define=AETHER_EXPECT_SIGLUS_OFF=true` in a build with the provider
disabled to check detection and the existing save directory.

The optional macOS, iOS and Android BGI/Ethornell players use the pinned AetherInternal
provider and the shared audio and movie adapters. BGI keeps its game-local
`savedata` directory, with a per-game fallback in app storage when the game
directory cannot host a save bank. With access to AetherInternal, run:

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_BGI=ON apps/flutter_app/build_macos.sh
AETHERKIRI_ENABLE_BGI=ON apps/flutter_app/build_ios.sh
```

On Android, initialize `packages/AetherUnzip` as well for save transfer, then
use `AETHERKIRI_ENABLE_BGI=ON apps/flutter_app/build_android.sh`. The normal
Android folder picker imports a private copy, including an existing
`savedata/BGI.gdb`. The APK keeps its API 24 minimum and supports both
`arm64-v8a` and `x86_64`.

The optional macOS and iOS KaGuYa players use the pinned AetherInternal provider.
It stores progress by game directory in app storage and can read existing
native `Save` files from the game directory. For managed iOS games, the path
relative to `Documents/Games` identifies the bank across container moves.
The first launch carries forward the known per-path bank or a portable
`Save` directory. After an iOS container move, the original library card
path can locate its old bank. Save backup and restore use the same bank
when the optional provider is off. With access to the package, build it as follows.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_KAGUYA=ON apps/flutter_app/build_macos.sh
AETHERKIRI_ENABLE_KAGUYA=ON apps/flutter_app/build_ios.sh --simulator
```

The iOS smoke test uses an original story and a resource-only menu. It opens
and cancels the menu, reopens it, saves, and loads the slot after restarting
the session.

```sh
fixture="$(mktemp -d)"
python3 tests/fixtures/kaguya_smoke/make_fixture.py "$fixture/game" "$fixture/defines.json"
cd apps/flutter_app
flutter test -d "${SIMULATOR_UDID:?Set the booted simulator UUID}" \
  --dart-define=AETHER_EXPECT_KAGUYA=true --dart-define-from-file="$fixture/defines.json" \
  integration_test/kaguya_ios_playback_test.dart
```

The same provider and native save format are available on Android. Initialize
`packages/AetherInternal` and `packages/AetherUnzip`, then run
`AETHERKIRI_ENABLE_KAGUYA=ON apps/flutter_app/build_android.sh`.

The optional macOS, iOS, and Android Escu:de / ACPX players use the pinned
AetherInternal provider and keep portable saves under the imported game's
`savedata` directory. They support WAV and Ogg playback, pitch, pan, loop
points, and the script's DirectSound effects, including chorus, compression,
distortion, echo, flanger, gargle, parametric EQ, and reverb. The mobile players
use the shared movie decoder and show script dialogs inside the player. On
Android, select the game folder through Files.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_ESCUDE=ON apps/flutter_app/build_macos.sh
AETHERKIRI_ENABLE_ESCUDE=ON apps/flutter_app/build_ios.sh --simulator
git submodule update --init packages/AetherUnzip
AETHERKIRI_ENABLE_ESCUDE=ON apps/flutter_app/build_android.sh
```

The iOS integration test imports an original ACPX script, loads and updates
an existing system save, dismisses and confirms a dialog, and plays a video.
Run it from the repository root after staging an iOS simulator build.

```sh
movie="$(base64 -i tests/fixtures/video_playback/ios_resume.mp4 | tr -d '\r\n')"
cd apps/flutter_app
flutter test -d "${SIMULATOR_UDID:?Set the booted simulator UUID}" \
  --dart-define=AETHER_EXPECT_ESCUDE=true --dart-define="AETHER_ESCUDE_MOVIE=$movie" \
  integration_test/escude_ios_playback_test.dart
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
The main window applies the game's always-on-top, resize and zoom-button
settings during play. Independent child windows require Provider support for
their frame and input. E-mote requires the optional SDK.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_YURIS=ON apps/flutter_app/build_macos.sh
```

The same option enables YU-RIS in Flutter iOS builds. The player uses the
native CPU frame and media hosts, the game's `savedata` bank and native dialogs.
The native Flash host composites embedded SWFs into the game frame and uses the
per-game cache for their SharedObjects.
The optional E-mote SDK can be used in an arm64 iPhone build or an x86_64
simulator build when its matching archive is installed. The iOS game runs
inside the app's single playback view.

```sh
AETHERKIRI_ENABLE_YURIS=ON apps/flutter_app/build_ios.sh --simulator --debug
```

Use a dedicated simulator for the Flutter integration fixture. The generated
SWF and the bundled movie exercise both media paths in the playback view.

```sh
python3 tests/native_flash_session/make_yuris_fixture.py out/yuris-ios-test
swf="$(base64 < out/yuris-ios-test/observatory.swf | tr -d '\n')"
movie="$(base64 < tests/fixtures/video_playback/ios_resume.mp4 | tr -d '\n')"
cd apps/flutter_app
flutter test -d "${SIMULATOR_UDID:?Set the booted simulator UUID}" \
  --dart-define=AETHER_EXPECT_YURIS=true --dart-define="AETHER_YURIS_FLASH=$swf" \
  --dart-define="AETHER_YURIS_MOVIE=$movie" integration_test/yuris_ios_playback_test.dart
```

The optional macOS SystemC player uses the pinned AetherInternal provider.
The provider writes to the game's `savedata` directory and can bring forward
matching saves from the original per-game Godot bank. The native host links
the SystemC E-mote adapter when the KiriKiri glue includes the official SDK.

```sh
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_SYSTEMC=ON apps/flutter_app/build_macos.sh
```

The same option enables SystemC's CPU renderer in Flutter iOS and Android
builds. Both use the native audio and movie host and the game's own
`savedata`. Select the game folder through Android Files on Android.

```sh
AETHERKIRI_ENABLE_SYSTEMC=ON apps/flutter_app/build_ios.sh
git submodule update --init packages/AetherUnzip
AETHERKIRI_ENABLE_SYSTEMC=ON apps/flutter_app/build_android.sh
```

With the Web toolchain active, `AETHERKIRI_ENABLE_SYSTEMC=ON apps/flutter_app/build_web.sh`
enables the software SystemC player. Import the game through the folder
picker. The browser stores saves locally and can import matching saves
from the same-origin Godot Web library.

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

The same option is available for the iOS Flutter host. The iOS arm64
simulator test uses an original synthetic WA2 script to play a short ASF
clip and update the game-local system flags.

```sh
AETHERKIRI_ENABLE_WA2=ON apps/flutter_app/build_ios.sh --simulator
ffmpeg -f lavfi -i color=0x42b785:s=160x120:r=24 \
  -f lavfi -i sine=frequency=523.25:sample_rate=44100 -t 2.5 \
  -c:v wmv2 -c:a wmav2 -f asf /tmp/aether-wa2-teaser.pak
cd apps/flutter_app
movie="$(base64 < /tmp/aether-wa2-teaser.pak | tr -d '\n')"
flutter test -d "${SIMULATOR_UDID:?Set the booted simulator UUID}" \
  "--dart-define=AETHER_WA2_MOVIE=$movie" \
  integration_test/wa2_playback_test.dart
```

Android can enable the same WA2 provider and media adapters. Initialize
`packages/AetherLeafTtt` and `packages/AetherUnzip`, then run
`AETHERKIRI_ENABLE_WA2=ON apps/flutter_app/build_android.sh`.
For the integration fixture, use a dedicated Android test emulator and
pass its ID in place of the iOS simulator UUID.

For the optional Minori preview, initialize `packages/AetherMinori`
and set `AETHERKIRI_ENABLE_MINORI=ON` when running `build_macos.sh`,
`build_ios.sh` or `build_android.sh`. For Android, install the Rust target for
the selected ABI, such as `rustup target add aarch64-linux-android` for
`arm64-v8a`. Minori uses the existing game-local `savedata/minori` directory.
Run `integration_test/minori_playback_test.dart` with the generated fixture
described below. Use a dedicated test emulator on Android. Add
`--movie path/to/160x120.avi` to the fixture generator with a clip longer
than seven seconds to exercise the skippable native movie path.

The iOS ExHIBIT preview is opt-in with `AETHERKIRI_ENABLE_EXHIBIT=ON`
when running `build_ios.sh`. Initialize `packages/AetherExHIBIT` first.
The provider uses Flutter's bundled CJK font, keeps the game's
`savedata` directory and composes films through the shared native media host.
The existing `integration_test/exhibit_playback_test.dart` exercises the
library and playback entry on macOS and iOS with a generated RLD fixture.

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
run `AETHERKIRI_ENABLE_EXHIBIT=ON apps/flutter_app/build_macos.sh` from the
repository root. Use `AETHERKIRI_EXHIBIT_DIR` to point to another checkout of
the pinned package. Import a game folder containing RLD scripts. The native
session uses the provider's original `savedata` layout and plays WMV through
the native movie and audio services. The game's display settings offer image
scaling and access to the keyboard shortcut editor. Import, export, and
screenshot requests open a macOS file panel. The app bundles third-party
notices under `Contents/Resources/licenses/exhibit`. ExHIBIT is off by default.

For the optional QLIE preview on macOS arm64, iOS, or Android, initialize
the authorized `packages/AetherELIQ` checkout and set `AETHERKIRI_ENABLE_QLIE=ON`
when running the platform's build script. Set `AETHERKIRI_ELIQ_DIR` to use
another checkout of the pinned package. The preview defaults to off.

Import the game folder and select the archive startup script in Game Details.
Leaving it empty uses `startup.s`. QLIE saves to the game-local `SaveData`
directory. The native host can bring a recognized Godot fallback bank forward
before launching or restoring a save. iOS automatic sync uses the existing
`savedata` cloud bank for managed games.

For the optional CMVS preview on macOS or iOS, initialize `packages/AetherCMVS`
and set `AETHERKIRI_ENABLE_CMVS=ON` when running `build_macos.sh` or
`build_ios.sh`. Choose a directory recognized by the provider's game profile
database. The provider keeps its existing `savedata` directory and per-game
fallback storage.

Linux x86-64 also supports optional CMVS through `build_linux.sh` with
`AETHERKIRI_ENABLE_CMVS=ON`. Initialize `packages/AetherCMVS`, install the
ALSA development headers and use Rust 1.90 or newer. The ALSA library is
supplied by the system. The bundle includes
the provider and linked Cargo notices under `licenses/providers/cmvs`.

For the optional macOS KiriKiri preview, initialize `packages/AetherKrkr` and
`packages/psdfile` recursively and set `AETHERKIRI_ENABLE_KRKR2=ON` when running
`build_macos.sh`. The default preview uses the existing CPU renderer and an
owning playback thread. It reads and writes the game's `savedata` directory.
Set `BUILD_NATIVE_HOST_KIRIKIRI_METAL=ON` to try Metal presentation. The host
uses Metal for texture upload, full clears, equal-size copies between distinct
textures and transfer to Flutter's IOSurface. Other drawing operations use the
engine's software implementations. The CPU renderer remains available when
Metal initialization fails.

`AETHERKIRI_ENABLE_KRKR2=ON` also enables KiriKiri when running
`build_ios.sh`. The iOS preview defaults to CPU rendering on a fixed
playback thread and keeps the game-local `savedata` directory.
`BUILD_NATIVE_HOST_KIRIKIRI_METAL=ON` enables the same Metal drawing
operations and presents the resulting IOSurface to Flutter. The CPU frame
path stays available when Metal presentation fails.

For optional macOS Artemis playback, use the pinned `AetherInternal`
checkout with its official macOS arm64 E-mote SDK. Set
`AETHERKIRI_ENABLE_KRKR2=ON` and `AETHERKIRI_ENABLE_ARTEMIS_RUNTIME=ON` when
running `build_macos.sh`. Pass `--release` to build and
package Release native libraries with Flutter's Release Runner. Debug is the
default. Game folders keep automatic engine selection and the Artemis save
path configured by the game. On macOS and iOS, the opt-in build uses Metal
for authored Artemis layer shaders after auto-selection picks Artemis.

With the native libraries staged by the build script, run the asset-free
fragment shader fixture from `apps/flutter_app`. It checks the rendered
pixels for both an Artemis import and a legacy KiriKiri import that selects
Artemis. Use `-d macos` or the iOS simulator ID.

```sh
flutter test -d macos integration_test/artemis_fragments_test.dart \
  --dart-define=AETHER_EXPECT_ARTEMIS_FRAGMENTS=true
```

The optional SoftPal preview on macOS and iOS uses the pinned SoftPal provider. It
keeps the game-local `savedata/softpal` bank and imports eligible older slots
through the provider's existing migration. The preview handles game dialogs,
native file selection, window geometry, game-directed aspect modes, in-game name
and stand text editors, and short HTTP(S) requests. macOS also handles cursor
positioning. On iOS the Files picker opens a file or selects a destination
folder for an editable save filename. In-game movies use the shared FFmpeg
and OpenAL player. Network requests follow the app's existing iOS transport
policy.

```sh
git submodule update --init packages/AetherSoftPal
AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=ON apps/flutter_app/build_macos.sh
AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=ON apps/flutter_app/build_ios.sh --simulator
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

For the iOS movie test, generate a PAC with `--case media --movie fixture.wmv`
and pass its base64 contents as `AETHER_SOFTPAL_MEDIA_FIXTURE` when running the
same integration test on a simulator.

For the optional Majiro preview on macOS or iOS, initialize
`packages/ReMajiro` at its pinned revision and use a current stable Rust
toolchain on `PATH`. The native player reads `scenario.arc` and renders with
offscreen Metal. Saves and save archives use
`majiro/<game-id-sha256>/savedata` in the preview's application storage.
iOS games under the managed library use a library-relative identity so their
saves survive an application container move. External folders retain the
original path-based identity.
On iOS, enable the provider with
`AETHERKIRI_ENABLE_MAJIRO=ON apps/flutter_app/build_ios.sh`. The same
generated fixture runs on an iOS simulator using its device UUID.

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

The Flutter Host workflow uploads a macOS arm64 preview, an unsigned iPhoneOS
IPA and an Android arm64 debug APK. It also checks the iOS simulator build and
the optional Share Sheet extension. The macOS job runs analysis, widget tests
and native integration tests. The fixtures exercise
library import, frame delivery, pause, resume, exit and reopening. The optional
Minori fixture also covers dialogue, choices, canceling a save, confirming a
Unicode save name and resuming the saved story after reopening.
[Flutter Host workflow](../../.github/workflows/flutter-host.yml)

To run the base checks locally after building the app:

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
`Documents/Games` folder. Godot and Flutter use the same automatic sync
preferences and cloud directories. The legacy `savedata` bank still uses
`saves.icloud_auto_sync` and `Documents/Games/<game-folder-name>/savedata`.
When the actual launch selects Artemis with a game-local `Save` or
case-preserved `SaveData` directory, automatic sync uses the locally configured
directory and the separate `artemis-saves` cloud bank. Enable that bank once
in game details. Its setting is stored under `saves.icloud_auto_sync_banks`,
so a savedata setting cannot enable it and old cloud backups remain accessible
with their original bank. An Artemis configuration that explicitly uses the
original `savedata` spelling retains the legacy bank. Before launch, sync
downloads an existing cloud bank or initializes one from local saves. During
play it checks for changes, flushes on backgrounding and checks again after
the native engine closes.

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

## Flutter preview on Windows x64

Use an x64 Windows 10 (1903 or later) or Windows 11 development host with
Flutter, Git, CMake 3.28 or later, and Visual Studio 2022 with the Desktop
development with C++ workload and Windows SDK. Set `VCPKG_ROOT` to a
bootstrapped vcpkg checkout. Enable Windows Developer Mode and clone with
`git clone -c core.symlinks=true` so Flutter can resolve the shared assets link.

From the Flutter app directory in PowerShell:

```powershell
git submodule update --init ../../packages/AetherONScripterYuri
.\build_windows.ps1 -Configuration Release
```

Use the complete `build/windows/x64/runner/Release` directory. It contains
`aether_player.exe`, the Flutter and Aether DLLs, and the runtime data. The
release bundle requires the x64 Microsoft Visual C++ runtime.
The `licenses` directory contains the bundled font and vcpkg notices.

The first Windows build supports importing ONScripter game folders, rendering
frames through a Flutter texture, pause and input, and writing saves to the
shared runtime's existing `savedata` location. Flutter library settings live
under `%LOCALAPPDATA%\Aether\Flutter`. The Godot build and launcher remain
available independently.

```powershell
.\build_windows.ps1 -Configuration Debug -NativeOnly -TestNative
flutter test integration_test/windows_playback_test.dart -d windows
```

The native fixture verifies frame colors, pause, input, save creation and
save restoration. The Flutter fixture exercises the library, texture and
control flow with a synthetic game in a Unicode-named directory.

The optional AliceSoft System 1–3 provider uses the same folder import and
keeps its slots under the game's `savedata/system3` directory. Initialize
its pinned YMFM dependency before enabling the provider.

```powershell
git submodule update --init --recursive ../../packages/AetherSystem3
.\build_windows.ps1 -System3 -Configuration Release
.\build_windows.ps1 -System3 -Configuration Debug -NativeOnly -TestNative
flutter test integration_test/windows_playback_test.dart -d windows --dart-define=AETHER_EXPECT_SYSTEM3=true
```

System 3.5/3.9 is a separate opt-in. Its ALD folders use the embedded player,
the Flutter input dialogs, and the game-local `savedata/xsystem35` bank.
The build includes the General MIDI soundfont and its notices.

```powershell
git submodule update --init ../../packages/AetherSystem35
.\build_windows.ps1 -XSystem35 -Configuration Release
.\build_windows.ps1 -XSystem35 -Configuration Debug -NativeOnly -TestNative
flutter test integration_test/windows_playback_test.dart -d windows --dart-define=AETHER_EXPECT_XSYSTEM35=true
```

RFVP is a separate opt-in for FVP game folders containing an HCB script.
The Windows host uses the pinned provider's software renderer in its Flutter
texture. Saves use the same game-local `savedata/rfvp` bank as other
standalone hosts. Install Rust with the `x86_64-pc-windows-msvc` target before
enabling it.

```powershell
git submodule update --init ../../packages/rfvp
rustup target add x86_64-pc-windows-msvc
.\build_windows.ps1 -Rfvp -Configuration Release
.\build_windows.ps1 -Rfvp -Configuration Debug -NativeOnly -TestNative
flutter test integration_test/windows_playback_test.dart -d windows --dart-define=AETHER_EXPECT_RFVP=true
```

The RFVP native test writes an original HCB fixture, checks its RGBA frames
and input, and loads its F5 save with F9 in a second process. The Flutter test
uses the fixture generated by `-TestNative`. Bundles with RFVP enabled include
its license, target Cargo dependency notices, and the Rust standard library
copyright file in `licenses/providers/rfvp`.

N2System is an opt-in for NitroSharp profiles and supported NPA game folders.
Install the x64 .NET 10 SDK on the Windows build machine and initialize
`AetherN2System` before running the same desktop build.

```powershell
git submodule update --init ../../packages/AetherN2System
.\build_windows.ps1 -N2System -Configuration Release
.\build_windows.ps1 -N2System -Configuration Release -NativeOnly -TestNative
```

The player loads the NativeAOT host, FFmpeg, OpenAL, FreeType and fonts from
the private `n2system-runtime` directory beside the Flutter executable.
Keep that directory with the bundle. It also contains provider notices, and
the player machine can run without a .NET SDK. The game keeps its saves under
`savedata/AetherN2System`.

The native check renders the fixture's NSS scenes, writes a game-local slot,
and restores it in a second process. Omit `-N2System` to build without the
provider and remove the staged runtime. The default native check verifies
that the folder is still recognized and ONScripter can play.

## Flutter preview on Web

From the repository root, activate the Emscripten SDK and set `VCPKG_ROOT` to
a bootstrapped vcpkg checkout.

```bash
source /path/to/emsdk/emsdk_env.sh
git submodule update --init packages/AetherONScripterYuri
apps/flutter_app/build_web.sh --release
npm ci
AETHERKIRI_WEB_DIR=apps/flutter_app/build/web npm exec -- vite preview --outDir . --host 127.0.0.1
```

Serve the complete `apps/flutter_app/build/web` directory over HTTPS or
localhost. Use a browser with WebAssembly threads and SIMD, SharedArrayBuffer,
directory selection, IndexedDB and Web Locks. Set
`Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`. The repository’s Vite server
already sets those headers.
The `licenses` directory contains the bundled font and vcpkg notices.

The preview imports ONScripter game folders and copies them into the site’s
IndexedDB-backed `/userfs/aether-flutter` store. Game-local `savedata` is
flushed when playback closes or pauses. Keep one Flutter game-library tab
open per origin. The browser’s storage quota applies to imported game files.
The Godot Web export is still available through `./build.sh web release`.

To build the optional KiriKiri CPU player, initialize the pinned engine and
PSD parser and enable KiriKiri:

```bash
git submodule update --init --recursive packages/AetherKrkr packages/psdfile
AETHERKIRI_ENABLE_KRKR2=ON apps/flutter_app/build_web.sh --release
```

Import a game directory or select a standalone XP3 archive. For imported
directories, the game details can select a specific top-level XP3. Files are
stored as browser Blobs and read on demand using the same RangeFS as the Godot
Web export. Game-local saves use KiriKiri's original layout in IndexedDB.
The first import also reads the matching Godot Web save bank when it exists
on the same origin. The browser's storage quota applies to Blob imports.
KiriKiri is off by default. It can be enabled alongside WA2 and Minori.

KaGuYa is off by default. With the Web toolchain active and access to the
pinned AetherInternal package, run:

```bash
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_KAGUYA=ON apps/flutter_app/build_web.sh --release
```

Import a game with the folder picker. KaGuYa can read existing game-local
`Save` files and recover the matching per-game bank from the same-origin
Godot Web library.

Escu:de is off by default. With access to the pinned AetherInternal package,
enable its browser player and use the game folder picker.

```bash
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_ESCUDE=ON apps/flutter_app/build_web.sh --release
```

The browser keeps the game's existing `savedata` files in its portable bank.
It also reads the matching same-origin Godot Web bank. The Web player uses
OpenAL for WAV and Vorbis with pitch, pan and loop points. DirectSound filters
are available through the Godot player.

YU-RIS is off by default. With the Web toolchain active and access to the
pinned AetherInternal package, enable the provider and import a game folder.

```bash
git submodule update --init packages/AetherInternal
AETHERKIRI_ENABLE_YURIS=ON apps/flutter_app/build_web.sh --release
```

The Web player supports local YPF and loose projects, YMV and FFmpeg movies,
and audio through OpenAL. Games keep their original `savedata`, and a matching
Godot Web save bank can be read from IndexedDB on the same origin. An existing
portable bank takes precedence over an older hashed bank so that each slot
stays together. Official E-mote and embedded Flash require a supported native
build. YU-RIS can change the browser tab title and request fullscreen. The
browser shell keeps control of its own visibility and size, so game requests
to hide, minimize, end the main window, or create a native child window have
no window effect. The runtime can still end playback through its exit command.

With private access to AetherLeafTtt, enable the WHITE ALBUM2 preview when
building the standalone Flutter player:

```bash
git submodule update --init packages/AetherLeafTtt
AETHERKIRI_ENABLE_WA2=ON apps/flutter_app/build_web.sh --release
```

The opt-in build uses the same provider, bundled font, and game-local save
layout as the native player. The browser plays WAV and Ogg clips through SDL
and decodes local ASF movies with Windows Media audio and video. System flags
at `savedata/wa2/sysflags.bin` and save slots in the imported copy are stored
in IndexedDB. The default ONS-only build retains the shared detector's
fallback and reports that the native session is unavailable for WA2 folders.

To verify the shared WebAssembly playback session independently of the UI:

```bash
apps/flutter_app/build_web.sh --release --native-only
node apps/flutter_app/native/web/playback_smoke.cjs \
  out/flutter-native/web/Release/apps/flutter_app/native/web/aether_runtime.js
```

For the opt-in build, use `Release-wa2` in that path and pass `--wa2` to
the smoke script. To exercise WA2 in the Flutter browser UI, generate a small
fixture using a local FFmpeg installation:

```bash
node apps/flutter_app/native/web/wa2_smoke_fixture.cjs /tmp/aether-wa2-web-fixture
```

Import the fixture using the library's folder picker. Start New Game on the
title screen to play a short tone followed by a green movie with its own audio
track. Return to the library after the story frame appears, then reload the
page to reopen the installed copy. The fixture sets system flags 10 and 11
while preserving the pre-existing value of flag 18.

Minori is a separate opt-in for supported PAZ game folders. The browser build
uses the same game-local `savedata/minori/save` layout and presents dialogue,
choices, and save names in Flutter. The AVI profile includes MPEG-4 and DivX
video with MP3 or 16-bit PCM audio. Use Rust nightly with `rust-src` to
build the threaded Emscripten standard library.

```bash
rustup toolchain install nightly --profile minimal --component rust-src
git submodule update --init packages/AetherMinori
RUSTUP_TOOLCHAIN=nightly AETHERKIRI_ENABLE_MINORI=ON apps/flutter_app/build_web.sh --release
```

The bundle stores the selected Rust dependencies' notices with the Minori
and Rust standard library notices under `licenses/minori`. Setting
`AETHERKIRI_ENABLE_MINORI=OFF` removes that provider and its package notices.
The opt-out build retains the shared detector's existing legacy fallback.

Run the native Wasm smoke with the asset-free fixture from
`tests/minori_native/make_playback_fixture.py`. The optional AVI in the fixture
also tests movie presentation and skipping.

```bash
node apps/flutter_app/native/web/minori_smoke.cjs \
  out/flutter-native/web/Release-minori/apps/flutter_app/native/web/aether_runtime.js \
  /tmp/aether-minori-fixture.json
```

Use the `Release` native build and append `off` to exercise the provider
fallback. The smoke writes a save in one Wasm process and resumes its named
script branch in a second process.
