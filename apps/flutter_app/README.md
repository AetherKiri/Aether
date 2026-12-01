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

### iOS interface preview

On a Mac with Xcode 26 or newer, Flutter 3.41.6 and CocoaPods:

```sh
cd apps/flutter_app
flutter pub get --enforce-lockfile
flutter build ios --simulator --debug --no-pub
xcrun simctl install booted build/ios/iphonesimulator/Runner.app
xcrun simctl launch booted org.github.krkr2.aetherFlutterIOSPreview
```

Game import and playback on iOS are being added in separate steps. The iOS
simulator build check is included in the Flutter Host workflow.

### macOS playback preview

Install Flutter 3.41.6, Xcode, CocoaPods, CMake, Ninja and vcpkg. Run from the repository
root:

```sh
git submodule update --init packages/AetherONScripterYuri
git submodule update --init --recursive packages/AetherSystem3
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

The [Flutter Host workflow](../../.github/workflows/flutter-host.yml) analyzes
the Dart code, runs widget tests, builds the native libraries and the app, and
runs the macOS integration test. The test uses asset-free fixtures to exercise
library import, frame delivery, pause, resume, exit and reopening with both Providers. To run
it locally after building the app:

```sh
cd apps/flutter_app
flutter -d macos test \
  "--dart-define=AETHER_ONS_SMOKE_SCRIPT=$(base64 < ../../tests/fixtures/onscripter_smoke/0.txt | tr -d '\n')" \
  integration_test/playback_test.dart
```

Flutter currently supports directory imports for the two included runtimes.
Video and Flash playback, the remaining Godot settings, additional platform
adapters and GPU shared frames are tracked in
[the migration plan](https://github.com/AetherKiri/Aether/issues/596).
