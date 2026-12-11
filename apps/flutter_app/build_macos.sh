#!/usr/bin/env bash
set -euo pipefail

app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app_dir/../.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
build_dir="$root/out/flutter-native/macos/debug"
stage_dir="$app_dir/build/aether_native"

export VCPKG_ROOT="${VCPKG_ROOT:-$root/.devtools/vcpkg}"
cmake_args=()
if [[ -n "${VCPKG_INSTALLED_DIR:-}" ]]; then
    cmake_args+=("-DVCPKG_INSTALLED_DIR=$VCPKG_INSTALLED_DIR" -DVCPKG_MANIFEST_INSTALL=OFF)
fi

cmake -S "$root" -B "$build_dir" -G Ninja \
    -DCMAKE_BUILD_TYPE=Debug -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
    -DVCPKG_TARGET_TRIPLET=arm64-osx -DENABLE_TESTS=OFF -DBUILD_TOOLS=OFF \
    -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_ONSCRIPTER=ON -DAETHERKIRI_ENABLE_SYSTEM3=ON \
    -DAETHERKIRI_ENABLE_XSYSTEM35=ON -DAETHERKIRI_ENABLE_N2SYSTEM=ON -DAETHERKIRI_ENABLE_SYSTEMNNN=ON \
    "-DAETHERKIRI_ENABLE_ENTISGLS=${AETHERKIRI_ENABLE_ENTISGLS:-OFF}" \
    "-DAETHERKIRI_ENABLE_EXHIBIT=${AETHERKIRI_ENABLE_EXHIBIT:-OFF}" \
    "-DAETHERKIRI_ENABLE_XSYSTEM4=${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" \
    "-DAETHERKIRI_ENABLE_RFVP=${AETHERKIRI_ENABLE_RFVP:-OFF}" \
    "-DAETHERKIRI_ENABLE_MINORI=${AETHERKIRI_ENABLE_MINORI:-OFF}" \
    "-DAETHERKIRI_ENABLE_WA2=${AETHERKIRI_ENABLE_WA2:-OFF}" \
    "-DAETHERKIRI_LEAFTTT_DIR=${AETHERKIRI_LEAFTTT_DIR:-$root/packages/AetherLeafTtt}" \
    "-DAETHERKIRI_ONSCRIPTERYURI_DIR=${AETHERKIRI_ONSCRIPTERYURI_DIR:-$root/packages/AetherONScripterYuri}" \
    -DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_GODOT_EXTENSION=OFF \
    -DBUILD_NATIVE_HOST=ON -DBUILD_NATIVE_HOST_SHARED=ON -DBUILD_NATIVE_HOST_ARCHIVE_IMPORT=ON \
    -DBUILD_NATIVE_HOST_MOVIES=ON -DBUILD_NATIVE_HOST_FLASH=ON -DBUILD_NATIVE_HOST_PROVIDER_MEDIA=ON \
    ${cmake_args[@]+"${cmake_args[@]}"}
cmake --build "$build_dir" --target aether_native_host aether_flash_session --parallel "${JOBS:-4}"

mkdir -p "$stage_dir"
cp "$build_dir/bridge/native_host/libaether_native_host.dylib" "$stage_dir/"
cp "$build_dir/bridge/native_host/libaether_flash_session.dylib" "$stage_dir/"
cp "$build_dir/abi/libengine_api.dylib" "$stage_dir/"
cp "$build_dir/n2system-runtime-publish.txt" "$stage_dir/"
entisgls_runtime="$(cat "$build_dir/entisgls-runtime-path.txt")"
if [[ -n "$entisgls_runtime" ]]; then
    cp "$entisgls_runtime" "$stage_dir/"
fi
printf '%s\n' "${entisgls_runtime##*/}" > "$stage_dir/entisgls-runtime.txt"
cp "$build_dir/bridge/renpy_runtime/libaether_renpy_sdl_hook.dylib" "$stage_dir/"
if [[ -n "${AETHER_RENPY_SDK:-}" ]]; then
    (cd "$AETHER_RENPY_SDK" && pwd) > "$stage_dir/renpy-runtime-publish.txt"
else
    : > "$stage_dir/renpy-runtime-publish.txt"
fi

cd "$app_dir"
"$flutter_bin" build macos --debug "$@"
