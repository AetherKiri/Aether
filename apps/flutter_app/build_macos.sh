#!/usr/bin/env bash
set -euo pipefail

app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app_dir/../.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
advhd="${AETHERKIRI_ENABLE_ADVHD:-OFF}"
catsystem2="${AETHERKIRI_ENABLE_CATSYSTEM2:-OFF}"
artemis="${AETHERKIRI_ENABLE_ARTEMIS_RUNTIME:-OFF}"
internal_dir="${AETHERKIRI_INTERNAL_DIR:-$root/packages/AetherInternal}"
build_mode=debug
flutter_args=()
for argument in "$@"; do
    case "$argument" in
        --debug|--release) build_mode="${argument#--}" ;;
        *) flutter_args+=("$argument") ;;
    esac
done
native_configuration=Debug
stage_dir="$app_dir/build/aether_native"
if [[ "$build_mode" == release ]]; then
    native_configuration=Release
    stage_dir="$stage_dir/Release"
fi
build_dir="$root/out/flutter-native/macos/$build_mode"

export VCPKG_ROOT="${VCPKG_ROOT:-$root/.devtools/vcpkg}"
cmake_args=()
frame_effects_shader_dependencies=OFF
if [[ -n "${VCPKG_INSTALLED_DIR:-}" ]]; then
    cmake_args+=("-DVCPKG_INSTALLED_DIR=$VCPKG_INSTALLED_DIR" -DVCPKG_MANIFEST_INSTALL=OFF)
elif [[ "$advhd" != ON && "$artemis" != ON &&
        ( "$catsystem2" == ON || "${AETHERKIRI_ENABLE_BGI:-OFF}" == ON ||
          "${AETHERKIRI_ENABLE_ESCUDE:-OFF}" == ON || "${AETHERKIRI_ENABLE_KAGUYA:-OFF}" == ON ||
          "${AETHERKIRI_ENABLE_SYSTEMC:-OFF}" == ON || "${AETHERKIRI_ENABLE_YURIS:-OFF}" == ON ) ]]; then
    # ADVHD and Artemis already select the shader dependency feature in the root CMake project.
    frame_effects="$(cmake --log-level=ERROR "-DAetherInternal_DIR=$internal_dir/cmake" \
        -P "$app_dir/native/apple/probe_private_frame_effects.cmake")"
    if [[ "$frame_effects" == ON ]]; then
        frame_effects_shader_dependencies=ON
    fi
fi

cmake -S "$root" -B "$build_dir" -G Ninja \
    "-DCMAKE_BUILD_TYPE=$native_configuration" -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DVCPKG_TARGET_TRIPLET=arm64-osx -DENABLE_TESTS=OFF -DBUILD_TOOLS=OFF \
    -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_ONSCRIPTER=ON -DAETHERKIRI_ENABLE_SYSTEM3=ON \
    -DAETHERKIRI_ENABLE_XSYSTEM35=ON -DAETHERKIRI_ENABLE_N2SYSTEM=ON -DAETHERKIRI_ENABLE_SYSTEMNNN=ON \
    "-DAETHERKIRI_N2SYSTEM_DIR=${AETHERKIRI_N2SYSTEM_DIR:-$root/packages/AetherN2System}" \
    "-DAETHERKIRI_ENABLE_BGI=${AETHERKIRI_ENABLE_BGI:-OFF}" \
    "-DAETHERKIRI_ENABLE_ESCUDE=${AETHERKIRI_ENABLE_ESCUDE:-OFF}" \
    "-DAETHERKIRI_ENABLE_YURIS=${AETHERKIRI_ENABLE_YURIS:-OFF}" \
    "-DAETHERKIRI_ENABLE_KAGUYA=${AETHERKIRI_ENABLE_KAGUYA:-OFF}" \
    "-DAETHERKIRI_ENABLE_SYSTEMC=${AETHERKIRI_ENABLE_SYSTEMC:-OFF}" \
    "-DBUILD_NATIVE_HOST_ADVHD=$advhd" \
    "-DAETHERKIRI_ENABLE_MAGES=${AETHERKIRI_ENABLE_MAGES:-OFF}" \
    "-DAETHERKIRI_ENABLE_SIGLUS=${AETHERKIRI_ENABLE_SIGLUS:-OFF}" \
    "-DAETHERKIRI_ENABLE_ENTISGLS=${AETHERKIRI_ENABLE_ENTISGLS:-OFF}" \
    "-DAETHERKIRI_ENABLE_EXHIBIT=${AETHERKIRI_ENABLE_EXHIBIT:-OFF}" \
    "-DAETHERKIRI_EXHIBIT_DIR=${AETHERKIRI_EXHIBIT_DIR:-$root/packages/AetherExHIBIT}" \
    "-DAETHERKIRI_ENABLE_NEXAS=${AETHERKIRI_ENABLE_NEXAS:-OFF}" \
    "-DAETHERKIRI_NEXAS_DIR=${AETHERKIRI_NEXAS_DIR:-$root/packages/AetherNeXAS}" \
    "-DAETHERKIRI_ENABLE_QLIE=${AETHERKIRI_ENABLE_QLIE:-OFF}" \
    "-DAETHERKIRI_ELIQ_DIR=${AETHERKIRI_ELIQ_DIR:-$root/packages/AetherELIQ}" \
    "-DAETHERKIRI_ENABLE_CMVS=${AETHERKIRI_ENABLE_CMVS:-OFF}" \
    "-DAETHERKIRI_ENABLE_SOFTPAL_RUNTIME=${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}" \
    "-DAETHERKIRI_ENABLE_XSYSTEM4=${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" \
    "-DAETHERKIRI_ENABLE_RFVP=${AETHERKIRI_ENABLE_RFVP:-OFF}" \
    "-DAETHERKIRI_ENABLE_KRKR2=${AETHERKIRI_ENABLE_KRKR2:-$catsystem2}" \
    "-DAETHERKIRI_KRKR_DIR=${AETHERKIRI_KRKR_DIR:-$root/packages/AetherKrkr}" \
    "-DAETHERKIRI_ENABLE_CATSYSTEM2=$catsystem2" \
    "-DAETHERKIRI_ENABLE_ARTEMIS_RUNTIME=$artemis" \
    "-DAETHERKIRI_INTERNAL_DIR=$internal_dir" \
    "-DAETHERKIRI_NATIVE_FRAME_EFFECTS_SHADER_DEPENDENCIES=$frame_effects_shader_dependencies" \
    "-DBUILD_NATIVE_HOST_KIRIKIRI_METAL=${BUILD_NATIVE_HOST_KIRIKIRI_METAL:-OFF}" \
    "-DAETHERKIRI_ENABLE_MINORI=${AETHERKIRI_ENABLE_MINORI:-OFF}" \
    "-DAETHERKIRI_ENABLE_WA2=${AETHERKIRI_ENABLE_WA2:-OFF}" \
    "-DAETHERKIRI_ENABLE_MAJIRO=${AETHERKIRI_ENABLE_MAJIRO:-OFF}" \
    "-DAETHERKIRI_LEAFTTT_DIR=${AETHERKIRI_LEAFTTT_DIR:-$root/packages/AetherLeafTtt}" \
    "-DAETHERKIRI_ONSCRIPTERYURI_DIR=${AETHERKIRI_ONSCRIPTERYURI_DIR:-$root/packages/AetherONScripterYuri}" \
    -DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_GODOT_EXTENSION=OFF \
    -DBUILD_FLUTTER_MACOS_HOST=ON \
    -DBUILD_NATIVE_HOST=ON -DBUILD_NATIVE_HOST_SHARED=ON -DBUILD_NATIVE_HOST_ARCHIVE_IMPORT=ON \
    -DBUILD_NATIVE_HOST_MOVIES=ON -DBUILD_NATIVE_HOST_FLASH=ON -DBUILD_NATIVE_HOST_PROVIDER_MEDIA=ON \
    ${cmake_args[@]+"${cmake_args[@]}"}
cmake --build "$build_dir" --target aether_native_host aether_flash_session --parallel "${JOBS:-4}"

mkdir -p "$stage_dir"
cp "$build_dir/bridge/native_host/libaether_native_host.dylib" "$stage_dir/"
cp "$build_dir/bridge/native_host/libaether_flash_session.dylib" "$stage_dir/"
cp "$build_dir/abi/libengine_api.dylib" "$stage_dir/"
cp "$build_dir/n2system-runtime-publish.txt" "$stage_dir/"
cp "$build_dir/exhibit-notices-path.txt" "$stage_dir/"
mages_runtime="$(cat "$build_dir/mages-runtime-path.txt")"
if [[ -n "$mages_runtime" ]]; then
    cp "$mages_runtime" "$stage_dir/"
    mkdir -p "$stage_dir/mages-data"
    rsync -a --delete "$build_dir/bridge/mages_runtime/mages-data/" "$stage_dir/mages-data/"
fi
printf '%s\n' "${mages_runtime##*/}" > "$stage_dir/mages-runtime.txt"
entisgls_runtime="$(cat "$build_dir/entisgls-runtime-path.txt")"
if [[ -n "$entisgls_runtime" ]]; then
    cp "$entisgls_runtime" "$stage_dir/"
fi
printf '%s\n' "${entisgls_runtime##*/}" > "$stage_dir/entisgls-runtime.txt"
majiro_runtime="$(cat "$build_dir/majiro-runtime-path.txt")"
if [[ -n "$majiro_runtime" ]]; then
    cp "$majiro_runtime" "$stage_dir/"
fi
printf '%s\n' "${majiro_runtime##*/}" > "$stage_dir/majiro-runtime.txt"
cp "$build_dir/bridge/renpy_runtime/libaether_renpy_sdl_hook.dylib" "$stage_dir/"
if [[ -n "${AETHER_RENPY_SDK:-}" ]]; then
    (cd "$AETHER_RENPY_SDK" && pwd) > "$stage_dir/renpy-runtime-publish.txt"
else
    : > "$stage_dir/renpy-runtime-publish.txt"
fi

cd "$app_dir"
"$flutter_bin" build macos "--$build_mode" ${flutter_args[@]+"${flutter_args[@]}"}
