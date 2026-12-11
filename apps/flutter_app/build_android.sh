#!/usr/bin/env bash
set -euo pipefail

app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app_dir/../.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
mode="debug"
native_only=false
if [[ "${1:-}" == --debug || "${1:-}" == --profile || "${1:-}" == --release ]]; then
    mode="${1#--}"
    shift
fi
if [[ "${1:-}" == --native-only ]]; then
    native_only=true
    shift
fi
abi="${AETHER_ANDROID_ABI:-arm64-v8a}"
case "$abi" in
    arm64-v8a) platform="android-arm64" ;;
    x86_64) platform="android-x64" ;;
    *) printf 'Unsupported Flutter Android ABI %s\n' "$abi" >&2; exit 2 ;;
esac

sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
ndk_version="28.2.13676358"
ndk="${sdk:+$sdk/ndk/$ndk_version}"
if [[ ! -f "$ndk/build/cmake/android.toolchain.cmake" ]]; then
    printf 'Set ANDROID_HOME to the Android SDK containing NDK %s.\n' "$ndk_version" >&2
    exit 2
fi
export ANDROID_HOME="$sdk"
export ANDROID_NDK_HOME="$ndk"
export VCPKG_ROOT="${VCPKG_ROOT:-$root/.devtools/vcpkg}"
export ORG_GRADLE_PROJECT_aetherAndroidAbi="$abi"

build_dir="$root/out/flutter-native/android/$abi/$mode"
stage_dir="$app_dir/build/aether_android/$mode"
configuration="Release"
if [[ "$mode" == debug ]]; then configuration="Debug"; fi
features=""
runtime_options=()
AETHERKIRI_ENABLE_XSYSTEM4="${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}"
AETHERKIRI_ENABLE_SYSTEMNNN="${AETHERKIRI_ENABLE_SYSTEMNNN:-OFF}"
for runtime in onscripter:ONSCRIPTER system3:SYSTEM3 xsystem35:XSYSTEM35 xsystem4:XSYSTEM4 systemnnn:SYSTEMNNN; do
    feature="${runtime%%:*}"
    option="AETHERKIRI_ENABLE_${runtime#*:}"
    enabled="${!option:-ON}"
    case "$enabled" in
        ON) features="${features:+$features;}$feature" ;;
        OFF) ;;
        *) printf '%s must be ON or OFF.\n' "$option" >&2; exit 2 ;;
    esac
    runtime_options+=("-D$option=$enabled")
done

cmake -S "$root" -B "$build_dir" -G Ninja \
    "-DCMAKE_BUILD_TYPE=$configuration" -DVCPKG_TARGET_ANDROID=ON \
    "-DANDROID_ABI=$abi" -DANDROID_PLATFORM=android-24 -DANDROID_STL=c++_shared \
    "-DVCPKG_MANIFEST_DIR=$app_dir/native/android" "-DVCPKG_MANIFEST_FEATURES=$features" \
    "-DVCPKG_OVERLAY_PORTS=$root/vcpkg/ports" "-DVCPKG_OVERLAY_TRIPLETS=$root/vcpkg/triplets" \
    -DAETHERKIRI_RUNTIMES_DEFAULT=OFF "${runtime_options[@]}" \
    "-DAETHERKIRI_ONSCRIPTERYURI_DIR=${AETHERKIRI_ONSCRIPTERYURI_DIR:-$root/packages/AetherONScripterYuri}" \
    -DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_GODOT_EXTENSION=OFF \
    -DBUILD_NATIVE_HOST=ON -DBUILD_NATIVE_HOST_SHARED=ON -DBUILD_FLUTTER_ANDROID_HOST=ON \
    "-DBUILD_NATIVE_HOST_MOVIES=$AETHERKIRI_ENABLE_SYSTEMNNN" \
    -DENABLE_TESTS=OFF -DBUILD_TOOLS=OFF
cmake --build "$build_dir" --target aether_flutter_android --parallel "${JOBS:-4}"

mkdir -p "$stage_dir/assets"
jni_stage="$(mktemp -d "$stage_dir/.jni.XXXXXXXX")"
trap 'rm -rf "$jni_stage"' EXIT
cmake --install "$build_dir" --component FlutterAndroid --prefix "$jni_stage"
mkdir -p "$stage_dir/jni"
rm -rf "$stage_dir/jni/$abi"
mv "$jni_stage/$abi" "$stage_dir/jni/"
cp "$root/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf" "$stage_dir/assets/"
cp "$root/bridge/tyrano_runtime/host.js" "$stage_dir/assets/aether_tyrano_host.js"

if ! $native_only; then
    cd "$app_dir"
    "$flutter_bin" build apk "--$mode" --target-platform "$platform" "$@"
    python3 native/android/verify_apk.py "$abi" "$ndk" "build/app/outputs/flutter-apk/app-$mode.apk"
fi
