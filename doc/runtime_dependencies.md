# Building selected runtimes

Use a fresh CMake build directory for each selection. `AETHERKIRI_RUNTIMES_DEFAULT=OFF` changes the defaults for new cache entries. An existing `AETHERKIRI_ENABLE_*` value still wins. The platform packaging scripts select additional product features, so use CMake directly to check a single provider.

## Siglus on Linux

Start from a checkout without recursive submodules. Install the [build prerequisites](../README.md#build), including stable Rust, and set `VCPKG_ROOT` to a bootstrapped vcpkg checkout. The following builds the Siglus and RealLive provider and links the Godot extension on Linux x86-64.

```bash
git submodule update --init --depth 1 -- packages/AetherSiglus packages/AetherUnzip
cmake -S . -B out/siglus -G Ninja -DCMAKE_BUILD_TYPE=Debug -DLINUX=ON \
  -DCMAKE_TOOLCHAIN_FILE="$VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" \
  -DVCPKG_TARGET_TRIPLET=x64-linux -DVCPKG_OVERLAY_TRIPLETS="$PWD/vcpkg/triplets" \
  -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_INTERNAL=OFF \
  -DAETHERKIRI_ENABLE_SIGLUS=ON -DBUILD_ENGINE_API=ON -DBUILD_GODOT_EXTENSION=ON \
  -DENABLE_TESTS=ON -DBUILD_TOOLS=OFF
cmake --build out/siglus --parallel 2 --target aether_siglus_runtime aether_kiri_godot siglus-runtime-jpeg
out/siglus/tests/unit-tests/siglus_runtime/siglus-runtime-jpeg
```

For MAGES, substitute `AetherMAGES`, `AETHERKIRI_ENABLE_MAGES=ON`, a new build directory and the targets `aether_mages_runtime` and `aether_kiri_godot`. For Flash, use `ruffle`, `AETHERKIRI_ENABLE_FLASH=ON`, Java 17 or later and the targets `aether_flash_build` and `aether_kiri_godot`. The [minimal checkout workflow](../.github/workflows/minimal-runtimes.yml) runs each case in a separate job. The shared vcpkg manifest still installs common libraries.

## Native host without Godot

The native host can load the ONS provider without the Godot archive importer. Use a separate checkout for a strict dependency check.

```bash
git submodule update --init --depth 1 -- packages/AetherONScripterYuri
cmake -S . -B out/ons -G Ninja -DCMAKE_BUILD_TYPE=Debug -DLINUX=ON \
  -DCMAKE_TOOLCHAIN_FILE="$VCPKG_ROOT/scripts/buildsystems/vcpkg.cmake" \
  -DVCPKG_TARGET_TRIPLET=x64-linux -DVCPKG_OVERLAY_TRIPLETS="$PWD/vcpkg/triplets" \
  -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_INTERNAL=OFF \
  -DAETHERKIRI_ENABLE_ONSCRIPTER=ON -DBUILD_ENGINE_API=ON -DBUILD_NATIVE_HOST=ON \
  -DBUILD_GODOT_EXTENSION=OFF -DENABLE_TESTS=OFF -DBUILD_TOOLS=OFF
cmake --build out/ons --parallel 2 --target aether_native_host
```

## Checkout reference

Append the first column to `AETHERKIRI_ENABLE_` and pass `=ON` to enable a provider or `=OFF` to exclude it. Each package name is relative to `packages/`. The table lists engine sources in addition to the host. The native Godot extension requires `AetherUnzip` for archive import. Web and mobile builds have separate platform constraints. See [native host contracts](../bridge/native_host/README.md) for the providers supported by that host.

| Switch suffix | Required checkout | Additional requirements and optional features |
| --- | --- | --- |
| KRKR2 | AetherKrkr | Override with `AETHERKIRI_KRKR_DIR`. PSD sources come from vcpkg. |
| ARTEMIS_RUNTIME | AetherArtemis, AetherKrkr | Enable KRKR2 for the host and display bridge. Override the package with `AETHERKIRI_ARTEMIS_DIR`. |
| CATSYSTEM2 | AetherInternal, AetherKrkr | Enable KRKR2 for the host. See the shared E-mote headers below. |
| NEXAS | AetherNeXAS, AetherKrkr | Enable KRKR2 for movie playback, BUILD_ENGINE_API and BUILD_GODOT_EXTENSION on native platforms. |
| QLIE | AetherELIQ | Enable BUILD_ENGINE_API and BUILD_GODOT_EXTENSION on native platforms. KRKR2 adds a font fallback. The standalone renderer works with KRKR2 off. |
| SIGLUS | AetherSiglus | Stable Rust. Also supplies RealLive. |
| MAGES | AetherMAGES | Embedded impacto host. Shares the default OpenAL output callback with Siglus and KiriKiri. |
| ONSCRIPTER | AetherONScripterYuri | Also supported by BUILD_NATIVE_HOST. |
| SYSTEMNNN | AetherSystemNNN | Also supported by BUILD_NATIVE_HOST. |
| SHIINARIO | AetherShiinaRio | Also supported by BUILD_NATIVE_HOST. |
| SYSTEM3 | AetherSystem3 | Uses the ymfm overlay port. |
| XSYSTEM35 | AetherSystem35 | Can be selected independently of SYSTEM3. |
| XSYSTEM4 | AetherSystem4 | Native SDL integration. |
| CMVS | AetherCMVS | Rust toolchain. |
| MINORI | AetherMinori | Rust toolchain. |
| ENTISGLS | AetherEntisGLS | SDL and Loquaty sources come from pinned ports. |
| N2SYSTEM | AetherN2System | .NET 10 NativeAOT. Unavailable on Web. |
| LIVEMAKER | AetherLiveMaker | .NET 10 NativeAOT. Unavailable on Web. |
| WA2 | AetherLeafTtt | Independent of KRKR2. Disable WA2 in direct public CMake builds without this package. |
| BGI, SYSTEMC, KAGUYA, SILKY, NEKOSDK, CSYSTEM, MALIE, EAGLS, ATS, TMRHIRO, ESCUDE, YURIS | AetherInternal | Select each separately. Shared decompression and text rendering do not require the YU-RIS or BGI providers. |
| ADVHD | AetherInternal, AetherArtemis | Uses the prefixed Lua 5.1 target and shared headers with ARTEMIS_RUNTIME and KRKR2 off. |
| EXHIBIT | AetherExHIBIT | The host can supply the optional aPLib target. |
| SOFTPAL_RUNTIME | AetherSoftPal | Explicit opt-in for direct CMake builds. |
| LUCA | AetherLuca | Explicit opt-in for direct CMake builds. |
| MAJIRO | ReMajiro | Rust toolchain. Defaults on for macOS and Android arm64 product builds. |
| RFVP | rfvp | Rust toolchain. Explicit opt-in for direct CMake builds. |
| FLASH | ruffle | Stable Rust and Java 17 or later. Keep the pinned upstream tree unchanged. |
| TYRANO | None | Built into the application host. |
| RENPY | None | Packaging stages a separate platform runtime via the scripts under `tools/`. |

## Optional components

Use `AETHERKIRI_ENABLE_INTERNAL=OFF` to exclude AetherInternal. Other restricted packages have their own switches. Initialize only packages you can read. To run QLIE tests without registering the provider, set `ENABLE_TESTS=ON` and `AETHERKIRI_BUILD_QLIE_TESTS=ON` on a desktop target with AetherELIQ checked out.

The shared E-mote bridge uses the public headers in `AetherArtemis/include`. Consumers of these headers can leave the Artemis runtime disabled. For SDK rendering on supported platforms, install the SDK with `packages/AetherInternal/tools/install_emote_sdk.sh`. Set `AETHERKIRI_ENABLE_EMOTE_SDK=OFF` to build without the SDK. Keep the headers for consumers that also use the bridge types in their fallback code.

Unity packaging uses `AetherUnity` and a separate Apple codec manifest. Set `AETHER_UNITY_CUBISM_SDK` to a directory containing `Core/lib` to select a Cubism SDK explicitly. Otherwise the staging tools check the enabled Internal package. If the selected archive is missing the player is packaged without Cubism.
