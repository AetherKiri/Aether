# Aether Flutter playback host

The macOS arm64 preview uses the shared launch router, `RuntimeSession`,
`engine_*` and Provider v1 in this repository. This build includes
ONScripterYuri and AliceSoft System 1–3. The macOS adapter feeds native RGBA
frames into a Flutter texture and forwards keyboard, mouse and app activity.
The Flutter page follows the Godot player's black letterbox, loading card and
exit confirmation. The Godot app is the production library and player.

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
writable game folder with **Open Game**. System 1–3 uses the same game-local
`savedata` root as Godot. ONS prefers its game-local saves and can fall back
to the preview app's sandbox. Use a game copy for compatibility testing.

The [Flutter Host workflow](../../.github/workflows/flutter-host.yml) analyzes
the Dart code, runs widget tests, builds the native libraries and the app, and
runs the macOS integration test. The test uses asset-free fixtures to exercise
frame delivery, pause, resume, exit and reopening with both Providers. To run
it locally after building the app:

```sh
cd apps/flutter_app
flutter -d macos test \
  "--dart-define=AETHER_ONS_SMOKE_SCRIPT=$(base64 < ../../tests/fixtures/onscripter_smoke/0.txt | tr -d '\n')" \
  integration_test/playback_test.dart
```

The preview covers the playback page on macOS. The full library, other platform
adapters, GPU shared frames and game-script media are tracked in
[the migration plan](https://github.com/AetherKiri/Aether/issues/596).
