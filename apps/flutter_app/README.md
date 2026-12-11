# Aether Flutter playback host

The macOS arm64 preview uses the shared launch router, `RuntimeSession`,
`engine_*` and Provider v1 in this repository. This build includes
ONScripterYuri and AliceSoft System 1–3. The macOS adapter feeds native RGBA
frames into a Flutter texture and forwards keyboard, mouse and app activity.
The preview opens to the Astryx navigation, game library and settings layout
from the Godot app. The player follows Godot's black letterbox, loading card and
exit confirmation. On iOS 26 the compact shell can embed UIKit's Liquid Glass
tab bar through the local iOS plugin. The plugin requires an iOS runner built
with Xcode 26 so UIKit supplies the new material. The Flutter navigation bar
also serves as the fallback for earlier iOS versions and the other platforms.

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
git submodule update --init packages/ruffle
rustup target add aarch64-apple-ios-sim x86_64-apple-ios
apps/flutter_app/build_ios.sh --simulator --debug --no-pub
xcrun simctl install booted apps/flutter_app/build/ios/iphonesimulator/Runner.app
xcrun simctl launch booted org.github.krkr2.aetherFlutterIOSPreview
```

**Import** opens Files for a game folder or compressed archive. The preview
keeps an access bookmark and the shared native detector supplies the runtime
and launch hint. ONScripterYuri, AliceSoft System 1–3 and System 3.5/3.9 run
through the shared native session. The iOS simulator job exercises importing,
playing and reopening all three providers with game-local saves, plus video
and interactive Flash playback.
Device builds use the `aarch64-apple-ios` Rust target.

### macOS playback preview

Install Flutter 3.41.6, Xcode, CocoaPods, CMake, Ninja, vcpkg, current stable
Rust and Java 17 or newer. Run from the repository root:

```sh
git submodule update --init packages/AetherONScripterYuri
git submodule update --init --recursive packages/AetherSystem3
git submodule update --init --recursive packages/AetherSystem35
git submodule update --init --recursive packages/AetherUnzip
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
to the preview app's sandbox. Use a game copy for compatibility testing.

The [Flutter Host workflow](../../.github/workflows/flutter-host.yml) uploads a
macOS arm64 app archive, an unsigned iOS device IPA, and an Android debug APK.
The macOS job also analyzes Dart, runs widget tests, and uses asset-free
fixtures to exercise import, frame delivery, pause, resume, exit and reopening
with both Providers. To run that test locally after building the app:

```sh
cd apps/flutter_app
flutter -d macos test \
  "--dart-define=AETHER_ONS_SMOKE_SCRIPT=$(base64 < ../../tests/fixtures/onscripter_smoke/0.txt | tr -d '\n')" \
  integration_test/playback_test.dart
```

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
