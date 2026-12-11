#!/usr/bin/env bash
set -euo pipefail

app="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app/../.." && pwd)"
mode=release
configuration=Release
native_only=false
for option in "$@"; do
    case "$option" in
        --debug) mode=debug; configuration=Debug ;;
        --release) mode=release; configuration=Release ;;
        --native-only) native_only=true ;;
        *) printf 'Usage: %s [--debug|--release] [--native-only]\n' "$0" >&2; exit 2 ;;
    esac
done

emscripten="${EMSCRIPTEN_ROOT:-${EMSDK:+$EMSDK/upstream/emscripten}}"
toolchain="$emscripten/cmake/Modules/Platform/Emscripten.cmake"
if [[ ! -f "$toolchain" || -z "${VCPKG_ROOT:-}" ]]; then
    printf '%s\n' 'Activate Emscripten and set VCPKG_ROOT to a bootstrapped vcpkg checkout.' >&2
    exit 1
fi
export EMSCRIPTEN_ROOT="$emscripten"
if [[ -z "${EMSDK_PYTHON:-}" ]]; then
    export EMSDK_PYTHON="$(command -v python3)"
fi

wa2="${AETHERKIRI_ENABLE_WA2:-OFF}"
minori="${AETHERKIRI_ENABLE_MINORI:-OFF}"
kirikiri="${AETHERKIRI_ENABLE_KRKR2:-OFF}"
systemc="${AETHERKIRI_ENABLE_SYSTEMC:-OFF}"
kaguya="${AETHERKIRI_ENABLE_KAGUYA:-OFF}"
escude="${AETHERKIRI_ENABLE_ESCUDE:-OFF}"
yuris="${AETHERKIRI_ENABLE_YURIS:-OFF}"
internal_dir="${AETHERKIRI_INTERNAL_DIR:-$root/packages/AetherInternal}"
for enabled in "$wa2" "$minori" "$kirikiri" "$systemc" "$kaguya" "$escude" "$yuris"; do
    case "$enabled" in
        ON|OFF) ;;
        *) printf '%s\n' 'AETHERKIRI_ENABLE_WA2, AETHERKIRI_ENABLE_MINORI, AETHERKIRI_ENABLE_KRKR2, AETHERKIRI_ENABLE_SYSTEMC, AETHERKIRI_ENABLE_KAGUYA, AETHERKIRI_ENABLE_ESCUDE and AETHERKIRI_ENABLE_YURIS must be ON or OFF.' >&2; exit 2 ;;
    esac
done

native="$root/out/flutter-native/web/$configuration"
features=""
provider_media=OFF
native_args=()
if [[ "$wa2" == ON ]]; then
    native="$native-wa2"
    features=wa2
    provider_media=ON
fi
if [[ "$minori" == ON ]]; then
    if ! cargo_bin="$(command -v cargo)"; then
        printf '%s\n' 'Activate the nightly Rust toolchain with Cargo on PATH for Web Minori.' >&2
        exit 1
    fi
    native="$native-minori"
    features="${features:+$features;}minori"
    provider_media=ON
    native_args+=("-DCARGO_EXECUTABLE=$cargo_bin")
fi
if [[ "$kirikiri" == ON ]]; then
    if [[ ! -f "$root/packages/AetherKrkr/CMakeLists.txt" ||
          ! -f "$root/packages/psdfile/external/psdparse/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize packages/AetherKrkr and packages/psdfile recursively for Web KiriKiri.' >&2
        exit 1
    fi
    native="$root/out/flutter-native/web/$configuration-kirikiri"
    # The KiriKiri codec build also includes the WA2 and Minori codecs.
    features=kirikiri
    native_args+=("-DOpenAL_DIR=$app/native/web/cmake")
fi
if [[ "$systemc" == ON ]]; then
    if [[ ! -f "$internal_dir/src/systemc_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter Web SystemC.' >&2
        exit 1
    fi
    native="$native-systemc"
    # The full local codec profile also covers WA2 and Minori.
    if [[ "$kirikiri" == ON ]]; then features="kirikiri;systemc"; else features=systemc; fi
    provider_media=ON
fi
if [[ "$kaguya" == ON ]]; then
    if [[ ! -f "$internal_dir/src/kaguya_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter Web KaGuYa.' >&2
        exit 1
    fi
    native="$native-kaguya"
    features="${features:+$features;}kaguya"
    provider_media=ON
fi
if [[ "$escude" == ON ]]; then
    if [[ ! -f "$internal_dir/src/escude_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter Web Escu:de.' >&2
        exit 1
    fi
    native="$native-escude"
    features="${features:+$features;}escude"
    provider_media=ON
fi
if [[ "$yuris" == ON ]]; then
    if [[ ! -f "$internal_dir/src/yuris_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter Web YU-RIS.' >&2
        exit 1
    fi
    native="$native-yuris"
    features="${features:+$features;}yuris"
    provider_media=ON
fi
cmake -S "$root" -B "$native" -G Ninja \
    -D "CMAKE_BUILD_TYPE=$configuration" \
    -D "VCPKG_MANIFEST_DIR=$app/native/web" \
    -D "VCPKG_MANIFEST_FEATURES=$features" \
    -D "VCPKG_OVERLAY_PORTS=$app/native/web/ports;$root/vcpkg/ports" \
    -D "VCPKG_OVERLAY_TRIPLETS=$root/vcpkg/triplets" \
    -D "VCPKG_CHAINLOAD_TOOLCHAIN_FILE=$toolchain" \
    -D VCPKG_TARGET_TRIPLET=wasm32-emscripten \
    -D AETHERKIRI_RUNTIMES_DEFAULT=OFF -D AETHERKIRI_ENABLE_ONSCRIPTER=ON \
    -D "AETHERKIRI_ENABLE_WA2=$wa2" -D "AETHERKIRI_ENABLE_MINORI=$minori" \
    -D "AETHERKIRI_ENABLE_KRKR2=$kirikiri" \
    -D "AETHERKIRI_ENABLE_SYSTEMC=$systemc" -D "AETHERKIRI_ENABLE_KAGUYA=$kaguya" \
    -D "AETHERKIRI_ENABLE_ESCUDE=$escude" -D "AETHERKIRI_ENABLE_YURIS=$yuris" \
    -D "AETHERKIRI_INTERNAL_DIR=$internal_dir" \
    -D "AETHERKIRI_MINORI_DIR=${AETHERKIRI_MINORI_DIR:-$root/packages/AetherMinori}" \
    -D "AETHERKIRI_LEAFTTT_DIR=${AETHERKIRI_LEAFTTT_DIR:-$root/packages/AetherLeafTtt}" \
    -D AETHERKIRI_ENABLE_INTERNAL=OFF -D BUILD_GODOT_EXTENSION=OFF \
    -D BUILD_TOOLS=OFF -D ENABLE_TESTS=OFF -D BUILD_NATIVE_HOST=ON \
    -D "BUILD_NATIVE_HOST_MOVIES=$provider_media" -D "BUILD_NATIVE_HOST_PROVIDER_MEDIA=$provider_media" \
    -D BUILD_FLUTTER_WEB_HOST=ON \
    ${native_args[@]+"${native_args[@]}"}
cmake --build "$native" --target aether-flutter-web --parallel "${AETHER_BUILD_JOBS:-8}"

if [[ "$native_only" == false ]]; then
    cd "$app"
    "${FLUTTER_BIN:-flutter}" build web "--$mode" --no-web-resources-cdn
    runtime="$app/build/web/runtime"
    licenses="$app/build/web/licenses"
    mkdir -p "$runtime" "$licenses/fonts" "$licenses/vcpkg"
    cp "$native/apps/flutter_app/native/web/"aether_runtime.{js,wasm} "$runtime/"
    cp "$root/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf" "$runtime/"
    cp "$root/apps/godot_app/assets/fonts/OFL.txt" "$licenses/fonts/NotoSansCJK-OFL.txt"
    cp "$root/apps/godot_app/assets/fonts/Figtree-OFL.txt" "$licenses/fonts/"
    share="$native/vcpkg_installed/wasm32-emscripten/share"
    for port in brotli bzip2 fmt freetype harfbuzz libiconv libjpeg-turbo libogg libpng \
        libvorbis libwebp lua nlohmann-json sdl2 sdl2-image sdl2-mixer sdl2-ttf spdlog zlib; do
        cp "$share/$port/copyright" "$licenses/vcpkg/$port.txt"
    done
    if [[ "$provider_media" == ON || "$kirikiri" == ON ]]; then
        cp "$emscripten/LICENSE" "$licenses/Emscripten.txt"
        cp "$share/ffmpeg/copyright" "$licenses/vcpkg/ffmpeg.txt"
    else
        rm -f "$licenses/vcpkg/ffmpeg.txt" "$licenses/Emscripten.txt"
    fi
    if [[ "$kirikiri" == ON || "$systemc" == ON || "$kaguya" == ON || "$escude" == ON || "$yuris" == ON ]]; then
        cp "$app/native/web/range_games.js" "$runtime/"
        cp "$root/scripts/web_export_range_fs.js" "$root/scripts/web_export_local_picker.js" "$runtime/"
    else
        rm -f "$runtime/range_games.js" "$runtime/web_export_range_fs.js" "$runtime/web_export_local_picker.js"
    fi
    if [[ "$kirikiri" == ON ]]; then
        cp "$root/apps/godot_app/assets/fonts/aetherkiri-runtime-symbols.ttf" "$runtime/"
        mkdir -p "$licenses/kirikiri"
        cp "$root/packages/AetherKrkr/LICENSE" "$licenses/kirikiri/AetherKrkr.txt"
        cp "$root/packages/psdfile/external/psdparse/LICENSE" "$licenses/kirikiri/psdparse.txt"
        for port in 7zip boost-locale expat highway jxrlib libarchive liblzma libsodium libxml2 lz4 \
            minizip oniguruma opencv4 openssl opus opusfile tinyxml2 uchardet unrar zstd; do
            cp "$share/$port/copyright" "$licenses/kirikiri/$port.txt"
        done
    else
        rm -f "$runtime/aetherkiri-runtime-symbols.ttf"
        rm -rf "$licenses/kirikiri"
    fi
    for runtime_id in systemc kaguya escude yuris; do
        if [[ "${!runtime_id}" == ON ]]; then
            mkdir -p "$licenses/$runtime_id"
            ports=(boost-locale openssl zstd)
            if [[ "$runtime_id" == escude ]]; then ports+=(oniguruma); fi
            for port in "${ports[@]}"; do
                cp "$share/$port/copyright" "$licenses/$runtime_id/$port.txt"
            done
        else
            rm -rf "$licenses/$runtime_id"
        fi
    done
    if [[ "$wa2" == ON ]]; then
        cp "${AETHERKIRI_LEAFTTT_DIR:-$root/packages/AetherLeafTtt}/THIRD_PARTY_NOTICES.md" "$licenses/AetherLeafTtt.md"
    else
        rm -f "$licenses/AetherLeafTtt.md"
    fi
    if [[ "$minori" == ON ]]; then
        minori_source="${AETHERKIRI_MINORI_DIR:-$root/packages/AetherMinori}"
        cargo_target="$native/packages/AetherMinori/cargo-target"
        profile=()
        if [[ "$mode" == release ]]; then profile=(--release); fi
        # Record the same locked target artifacts that went into the runtime.
        CARGO_TARGET_DIR="$cargo_target" \
            RUSTFLAGS='-C panic=abort -C target-feature=+atomics,+bulk-memory,+mutable-globals' \
            "$cargo_bin" build --locked --manifest-path "$minori_source/Cargo.toml" --lib \
                --target wasm32-unknown-emscripten -Z build-std=std,panic_abort \
                ${profile[@]+"${profile[@]}"} --message-format=json-render-diagnostics \
                > "$native/minori-cargo-artifacts.jsonl"
        "$EMSDK_PYTHON" native/web/stage_minori_notices.py \
            "$native/minori-cargo-artifacts.jsonl" "$minori_source" "$(rustc --print sysroot)" \
            "$licenses/minori"
    else
        rm -rf "$licenses/minori"
    fi
fi
