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
stage_dir="$app_dir/build/aether_android/$abi/$mode"
configuration="Release"
if [[ "$mode" == debug ]]; then configuration="Debug"; fi
features=""
runtime_options=()
AETHERKIRI_ENABLE_XSYSTEM4="${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}"
AETHERKIRI_ENABLE_SYSTEMNNN="${AETHERKIRI_ENABLE_SYSTEMNNN:-OFF}"
AETHERKIRI_ENABLE_CATSYSTEM2="${AETHERKIRI_ENABLE_CATSYSTEM2:-OFF}"
AETHERKIRI_ENABLE_ARTEMIS_RUNTIME="${AETHERKIRI_ENABLE_ARTEMIS_RUNTIME:-OFF}"
krkr_default=OFF
if [[ "$AETHERKIRI_ENABLE_CATSYSTEM2" == ON || "$AETHERKIRI_ENABLE_ARTEMIS_RUNTIME" == ON ]]; then
    krkr_default=ON
fi
AETHERKIRI_ENABLE_KRKR2="${AETHERKIRI_ENABLE_KRKR2:-$krkr_default}"
AETHERKIRI_ENABLE_WA2="${AETHERKIRI_ENABLE_WA2:-OFF}"
AETHERKIRI_ENABLE_RFVP="${AETHERKIRI_ENABLE_RFVP:-OFF}"
AETHERKIRI_ENABLE_MINORI="${AETHERKIRI_ENABLE_MINORI:-OFF}"
AETHERKIRI_ENABLE_N2SYSTEM="${AETHERKIRI_ENABLE_N2SYSTEM:-OFF}"
AETHERKIRI_ENABLE_ENTISGLS="${AETHERKIRI_ENABLE_ENTISGLS:-OFF}"
AETHERKIRI_ENABLE_EXHIBIT="${AETHERKIRI_ENABLE_EXHIBIT:-OFF}"
AETHERKIRI_ENABLE_MAJIRO="${AETHERKIRI_ENABLE_MAJIRO:-OFF}"
AETHERKIRI_MAJIRO_ANDROID_OPENSL="${AETHERKIRI_MAJIRO_ANDROID_OPENSL:-OFF}"
AETHERKIRI_ENABLE_SIGLUS="${AETHERKIRI_ENABLE_SIGLUS:-OFF}"
AETHERKIRI_ENABLE_SOFTPAL_RUNTIME="${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}"
AETHERKIRI_ENABLE_CMVS="${AETHERKIRI_ENABLE_CMVS:-OFF}"
AETHERKIRI_ENABLE_MAGES="${AETHERKIRI_ENABLE_MAGES:-OFF}"
AETHERKIRI_ENABLE_QLIE="${AETHERKIRI_ENABLE_QLIE:-OFF}"
AETHERKIRI_ENABLE_BGI="${AETHERKIRI_ENABLE_BGI:-OFF}"
AETHERKIRI_ENABLE_KAGUYA="${AETHERKIRI_ENABLE_KAGUYA:-OFF}"
AETHERKIRI_ENABLE_SYSTEMC="${AETHERKIRI_ENABLE_SYSTEMC:-OFF}"
AETHERKIRI_ENABLE_ESCUDE="${AETHERKIRI_ENABLE_ESCUDE:-OFF}"
AETHERKIRI_ENABLE_YURIS="${AETHERKIRI_ENABLE_YURIS:-OFF}"
AETHERKIRI_ENABLE_ADVHD="${AETHERKIRI_ENABLE_ADVHD:-OFF}"
internal_runtimes=(bgi:BGI kaguya:KAGUYA systemc:SYSTEMC escude:ESCUDE yuris:YURIS advhd:ADVHD)
flash="${AETHERKIRI_ENABLE_FLASH:-OFF}"
case "$flash" in
    ON|OFF) ;;
    *) printf 'AETHERKIRI_ENABLE_FLASH must be ON or OFF.\n' >&2; exit 2 ;;
esac
for runtime in onscripter:ONSCRIPTER system3:SYSTEM3 xsystem35:XSYSTEM35 xsystem4:XSYSTEM4 systemnnn:SYSTEMNNN catsystem2:CATSYSTEM2 artemis:ARTEMIS_RUNTIME kirikiri:KRKR2 wa2:WA2 minori:MINORI n2system:N2SYSTEM entisgls:ENTISGLS exhibit:EXHIBIT majiro:MAJIRO siglus:SIGLUS softpal:SOFTPAL_RUNTIME mages:MAGES qlie:QLIE "${internal_runtimes[@]}"; do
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
if [[ "$AETHERKIRI_ENABLE_ADVHD" == ON && "$abi" != arm64-v8a ]]; then
    printf 'ADVHD on Android requires arm64-v8a and its official E-mote SDK.\n' >&2
    exit 2
fi
apk_checks=("$abi" "$ndk" "build/app/outputs/flutter-apk/app-$mode.apk" --save-archives)
if [[ "$AETHERKIRI_ENABLE_ENTISGLS" == ON ]]; then
    apk_checks+=(--entisgls)
fi
if [[ "$AETHERKIRI_ENABLE_N2SYSTEM" == ON ]]; then
    if [[ "$abi" != arm64-v8a ]]; then
        printf 'N2System on Android requires arm64-v8a.\n' >&2
        exit 2
    fi
    apk_checks+=(--n2system)
    runtime_options+=("-DAETHERKIRI_N2SYSTEM_DIR=${AETHERKIRI_N2SYSTEM_DIR:-$root/packages/AetherN2System}")
fi
movies="${BUILD_NATIVE_HOST_MOVIES:-ON}"
case "$movies" in
    ON|OFF) ;;
    *) printf 'BUILD_NATIVE_HOST_MOVIES must be ON or OFF.\n' >&2; exit 2 ;;
esac
provider_media=OFF
if [[ "$AETHERKIRI_ENABLE_SYSTEMNNN" == ON ]]; then
    movies=ON
fi
if [[ "$AETHERKIRI_ENABLE_WA2" == ON || "$AETHERKIRI_ENABLE_MINORI" == ON ]]; then
    movies=ON
    provider_media=ON
fi
internal_dir=
if [[ "$AETHERKIRI_ENABLE_CATSYSTEM2" == ON ]]; then
    if [[ "$abi" != arm64-v8a ]]; then
        printf 'CatSystem2 on Android requires arm64-v8a and its official E-mote SDK.\n' >&2
        exit 2
    fi
    if [[ "$AETHERKIRI_ENABLE_KRKR2" != ON ]]; then
        printf 'CatSystem2 on Android requires AETHERKIRI_ENABLE_KRKR2=ON.\n' >&2
        exit 2
    fi
    internal_dir="${AETHERKIRI_INTERNAL_DIR:-$root/packages/AetherInternal}"
    if [[ ! -f "$internal_dir/cmake/AetherInternalConfig.cmake" ]]; then
        printf 'Initialize the pinned packages/AetherInternal submodule for Flutter Android CatSystem2.\n' >&2
        exit 1
    fi
    "$internal_dir/tools/install_emote_sdk.sh" --platform android --check
    apk_checks+=(--catsystem2)
fi
if [[ "$AETHERKIRI_ENABLE_ARTEMIS_RUNTIME" == ON ]]; then
    if [[ "$AETHERKIRI_ENABLE_KRKR2" != ON ]]; then
        printf 'Artemis on Android requires AETHERKIRI_ENABLE_KRKR2=ON.\n' >&2
        exit 2
    fi
    internal_dir="${AETHERKIRI_INTERNAL_DIR:-$root/packages/AetherInternal}"
    if [[ ! -f "$internal_dir/src/artemis/provider/ArtemisRuntimeProvider.cpp" ]]; then
        printf 'Initialize the pinned packages/AetherInternal submodule for Flutter Android Artemis.\n' >&2
        exit 1
    fi
    if [[ "$abi" == arm64-v8a && "$AETHERKIRI_ENABLE_CATSYSTEM2" == OFF ]]; then
        "$internal_dir/tools/install_emote_sdk.sh" --platform android --check
    fi
    apk_checks+=(--artemis)
fi
for runtime in "${internal_runtimes[@]}"; do
    internal_runtime="${runtime%%:*}"
    option="AETHERKIRI_ENABLE_${runtime#*:}"
    if [[ "${!option}" == ON ]]; then
        movies=ON
        provider_media=ON
        internal_dir="${AETHERKIRI_INTERNAL_DIR:-$root/packages/AetherInternal}"
        if [[ ! -f "$internal_dir/src/${internal_runtime}_runtime/CMakeLists.txt" ]]; then
            printf 'Initialize the pinned packages/AetherInternal submodule for Flutter Android %s.\n' "$internal_runtime" >&2
            exit 1
        fi
        apk_checks+=("--$internal_runtime")
    fi
done
if [[ "$AETHERKIRI_ENABLE_ADVHD" == ON && "$AETHERKIRI_ENABLE_CATSYSTEM2" == OFF &&
      "$AETHERKIRI_ENABLE_ARTEMIS_RUNTIME" == OFF ]]; then
    "$internal_dir/tools/install_emote_sdk.sh" --platform android --check
fi
if [[ -n "$internal_dir" ]]; then
    runtime_options+=("-DAETHERKIRI_INTERNAL_DIR=$internal_dir")
fi
case "${AETHERKIRI_ENABLE_NEXAS:-OFF}" in
    ON)
        features="${features:+$features;}nexas"
        movies=ON
        provider_media=ON
        ;;
    OFF) ;;
    *) printf '%s\n' 'AETHERKIRI_ENABLE_NEXAS must be ON or OFF.' >&2; exit 2 ;;
esac
runtime_options+=("-DAETHERKIRI_ENABLE_NEXAS=${AETHERKIRI_ENABLE_NEXAS:-OFF}"
    "-DAETHERKIRI_NEXAS_DIR=${AETHERKIRI_NEXAS_DIR:-$root/packages/AetherNeXAS}")
if [[ "$AETHERKIRI_ENABLE_EXHIBIT" == ON ]]; then
    movies=ON
    apk_checks+=(--exhibit)
    runtime_options+=("-DAETHERKIRI_EXHIBIT_DIR=${AETHERKIRI_EXHIBIT_DIR:-$root/packages/AetherExHIBIT}")
fi
if [[ "$AETHERKIRI_ENABLE_MAJIRO" == ON ]]; then
    movies=ON
    apk_checks+=(--majiro)
    runtime_options+=("-DAETHERKIRI_MAJIRO_DIR=${AETHERKIRI_MAJIRO_DIR:-$root/packages/ReMajiro}")
    runtime_options+=("-DAETHERKIRI_MAJIRO_ANDROID_OPENSL=$AETHERKIRI_MAJIRO_ANDROID_OPENSL")
    if [[ "$AETHERKIRI_MAJIRO_ANDROID_OPENSL" == ON ]]; then
        apk_checks+=(--majiro-opensl)
    fi
    if [[ -n "${AETHERKIRI_MAJIRO_ANDROID_CARGO_TARGET_DIR:-}" ]]; then
        runtime_options+=("-DAETHERKIRI_MAJIRO_ANDROID_CARGO_TARGET_DIR=$AETHERKIRI_MAJIRO_ANDROID_CARGO_TARGET_DIR")
    fi
fi
if [[ "$AETHERKIRI_ENABLE_MAGES" == ON ]]; then
    apk_checks+=(--mages)
    runtime_options+=(
        "-DAETHERKIRI_MAGES_DIR=${AETHERKIRI_MAGES_DIR:-$root/packages/AetherMAGES}"
    )
fi
if [[ "$AETHERKIRI_ENABLE_QLIE" == ON ]]; then
    apk_checks+=(--qlie)
    runtime_options+=("-DAETHERKIRI_ELIQ_DIR=${AETHERKIRI_ELIQ_DIR:-$root/packages/AetherELIQ}")
fi
if [[ "$AETHERKIRI_ENABLE_SIGLUS" == ON ]]; then
    apk_checks+=(--siglus)
    runtime_options+=(
        "-DAETHERKIRI_SIGLUS_DIR=${AETHERKIRI_SIGLUS_DIR:-$root/packages/AetherSiglus}"
        "-DAETHERKIRI_SIGLUS_ANDROID_CARGO_TARGET_DIR=${AETHERKIRI_SIGLUS_ANDROID_CARGO_TARGET_DIR:-}"
    )
fi
if [[ "$AETHERKIRI_ENABLE_SOFTPAL_RUNTIME" == ON ]]; then
    movies=ON
    apk_checks+=(--softpal)
    runtime_options+=("-DAETHERKIRI_SOFTPAL_DIR=${AETHERKIRI_SOFTPAL_DIR:-$root/packages/AetherSoftPal}")
fi
case "$AETHERKIRI_ENABLE_CMVS" in
    ON)
        apk_checks+=(--cmvs)
        runtime_options+=("-DAETHERKIRI_CMVS_DIR=${AETHERKIRI_CMVS_DIR:-$root/packages/AetherCMVS}")
        if [[ -n "${AETHERKIRI_CMVS_CARGO_TARGET_DIR:-}" ]]; then
            runtime_options+=("-DAETHERKIRI_CMVS_CARGO_TARGET_DIR=$AETHERKIRI_CMVS_CARGO_TARGET_DIR")
        fi
        ;;
    OFF) ;;
    *) printf 'AETHERKIRI_ENABLE_CMVS must be ON or OFF.\n' >&2; exit 2 ;;
esac
runtime_options+=("-DAETHERKIRI_ENABLE_CMVS=$AETHERKIRI_ENABLE_CMVS")
case "$AETHERKIRI_ENABLE_RFVP" in
    ON)
        apk_checks+=(--rfvp)
        runtime_options+=("-DAETHERKIRI_RFVP_DIR=${AETHERKIRI_RFVP_DIR:-$root/packages/rfvp}")
        ;;
    OFF) ;;
    *) printf 'AETHERKIRI_ENABLE_RFVP must be ON or OFF.\n' >&2; exit 2 ;;
esac
runtime_options+=("-DAETHERKIRI_ENABLE_RFVP=$AETHERKIRI_ENABLE_RFVP")

if [[ "$flash" == ON || "$AETHERKIRI_ENABLE_CMVS" == ON || "$AETHERKIRI_ENABLE_MAJIRO" == ON ||
      "$AETHERKIRI_ENABLE_MINORI" == ON || "$AETHERKIRI_ENABLE_SIGLUS" == ON || "$AETHERKIRI_ENABLE_RFVP" == ON ]]; then
    # Some providers discover cargo themselves. Use the same toolchain as the
    # CMake Rust resolver so they can share the native host's Rust libraries.
    if command -v rustup >/dev/null; then
        rustc_bin="$(rustup which rustc 2>/dev/null || true)"
        if [[ -n "$rustc_bin" && -x "${rustc_bin%/*}/cargo" ]]; then
            export PATH="${rustc_bin%/*}:$PATH"
        fi
    fi
fi

if [[ "$movies" == ON ]]; then
    features="${features:+$features;}movies"
fi

cmake -S "$root" -B "$build_dir" -G Ninja \
    "-DCMAKE_BUILD_TYPE=$configuration" -DVCPKG_TARGET_ANDROID=ON \
    "-DANDROID_ABI=$abi" -DANDROID_PLATFORM=android-24 -DANDROID_STL=c++_shared \
    "-DVCPKG_MANIFEST_DIR=$app_dir/native/android" "-DVCPKG_MANIFEST_FEATURES=$features" \
    "-DVCPKG_OVERLAY_PORTS=$root/vcpkg/ports" "-DVCPKG_OVERLAY_TRIPLETS=$root/vcpkg/triplets" \
    -DAETHERKIRI_RUNTIMES_DEFAULT=OFF "${runtime_options[@]}" \
    "-DAETHERKIRI_KRKR_DIR=${AETHERKIRI_KRKR_DIR:-$root/packages/AetherKrkr}" \
    "-DAETHERKIRI_ONSCRIPTERYURI_DIR=${AETHERKIRI_ONSCRIPTERYURI_DIR:-$root/packages/AetherONScripterYuri}" \
    -DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_GODOT_EXTENSION=OFF -DBUILD_GPU_BRIDGE=OFF \
    -DBUILD_NATIVE_HOST=ON -DBUILD_NATIVE_HOST_SHARED=ON -DBUILD_FLUTTER_ANDROID_HOST=ON \
    "-DBUILD_NATIVE_HOST_ANDROID_ARTEMIS_GLES=${BUILD_NATIVE_HOST_ANDROID_ARTEMIS_GLES:-OFF}" \
    "-DBUILD_NATIVE_HOST_ADVHD=$AETHERKIRI_ENABLE_ADVHD" \
    "-DBUILD_NATIVE_HOST_FLASH=$flash" \
    "-DBUILD_NATIVE_HOST_MOVIES=$movies" \
    "-DBUILD_NATIVE_HOST_PROVIDER_MEDIA=$provider_media" \
    -DBUILD_NATIVE_HOST_ARCHIVE_IMPORT=ON \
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
"$app_dir/native/stage_fallback_fonts.sh" "$stage_dir/assets"
mkdir -p "$stage_dir/assets/licenses"
cp "$root/apps/godot_app/assets/fonts/OFL.txt" "$stage_dir/assets/licenses/NotoSansCJK.txt"
cp "$root/apps/godot_app/assets/fonts/Figtree-OFL.txt" "$stage_dir/assets/licenses/Figtree.txt"
rm -rf "$stage_dir/assets/licenses/save-archives"
mv "$jni_stage/assets/licenses/save-archives" "$stage_dir/assets/licenses/"
cp "$root/bridge/tyrano_runtime/host.js" "$stage_dir/assets/aether_tyrano_host.js"
rm -rf "$stage_dir/assets/licenses/entisgls"
if [[ "$AETHERKIRI_ENABLE_ENTISGLS" == ON ]]; then
    mv "$jni_stage/assets/licenses/entisgls" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/exhibit"
if [[ "$AETHERKIRI_ENABLE_EXHIBIT" == ON ]]; then
    mv "$jni_stage/assets/licenses/exhibit" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/majiro"
if [[ "$AETHERKIRI_ENABLE_MAJIRO" == ON ]]; then
    mv "$jni_stage/assets/licenses/majiro" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/siglus"
if [[ "$AETHERKIRI_ENABLE_SIGLUS" == ON ]]; then
    mv "$jni_stage/assets/licenses/siglus" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/softpal"
if [[ "$AETHERKIRI_ENABLE_SOFTPAL_RUNTIME" == ON ]]; then
    mv "$jni_stage/assets/licenses/softpal" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/qlie"
if [[ "$AETHERKIRI_ENABLE_QLIE" == ON ]]; then
    mv "$jni_stage/assets/licenses/qlie" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/cmvs"
if [[ "$AETHERKIRI_ENABLE_CMVS" == ON ]]; then
    mv "$jni_stage/assets/licenses/cmvs" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/rfvp"
if [[ "$AETHERKIRI_ENABLE_RFVP" == ON ]]; then
    mv "$jni_stage/assets/licenses/rfvp" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/mages"
rm -f "$stage_dir/assets/aether-mages-data.zip" "$stage_dir/assets/aether-mages-data.sha256"
if [[ "$AETHERKIRI_ENABLE_MAGES" == ON ]]; then
    mv "$jni_stage/assets/licenses/mages" "$stage_dir/assets/licenses/"
    mv "$jni_stage/assets/aether-mages-data.zip" "$jni_stage/assets/aether-mages-data.sha256" "$stage_dir/assets/"
fi
for runtime in "${internal_runtimes[@]}"; do
    internal_runtime="${runtime%%:*}"
    option="AETHERKIRI_ENABLE_${runtime#*:}"
    rm -rf "$stage_dir/assets/licenses/$internal_runtime"
    if [[ "${!option}" == ON ]]; then
        mv "$jni_stage/assets/licenses/$internal_runtime" "$stage_dir/assets/licenses/"
    fi
done
rm -rf "$stage_dir/assets/licenses/catsystem2"
if [[ "$AETHERKIRI_ENABLE_CATSYSTEM2" == ON ]]; then
    mv "$jni_stage/assets/licenses/catsystem2" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/artemis"
if [[ "$AETHERKIRI_ENABLE_ARTEMIS_RUNTIME" == ON ]]; then
    mv "$jni_stage/assets/licenses/artemis" "$stage_dir/assets/licenses/"
fi
rm -rf "$stage_dir/assets/licenses/n2system"
if [[ "$AETHERKIRI_ENABLE_N2SYSTEM" == ON ]]; then
    cp "$jni_stage/assets/aether-n2system-veldrid-license.txt" "$stage_dir/assets/"
    mv "$jni_stage/assets/licenses/n2system" "$stage_dir/assets/licenses/"
else
    rm -f "$stage_dir/assets/aether-n2system-veldrid-license.txt"
fi
if [[ -n "${AETHER_RENPY_RUNTIME_DIR:-}" ]]; then
    python3 "$app_dir/native/android/stage_renpy.py" "$stage_dir/renpy" "$abi" --runtime "$AETHER_RENPY_RUNTIME_DIR"
    apk_checks+=(--renpy)
else
    python3 "$app_dir/native/android/stage_renpy.py" "$stage_dir/renpy" "$abi"
fi

if ! $native_only; then
    cd "$app_dir"
    "$flutter_bin" build apk "--$mode" --target-platform "$platform" "$@"
    python3 native/android/verify_apk.py "${apk_checks[@]}"
    if [[ "${AETHERKIRI_ENABLE_NEXAS:-OFF}" == ON ]]; then
        python3 "$root/.github/scripts/verify-nexas-release.py" --flutter --android-abi "$abi" \
            "build/app/outputs/flutter-apk/app-$mode.apk"
    fi
fi
