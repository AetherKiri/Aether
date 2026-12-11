#!/usr/bin/env bash
set -euo pipefail

app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app_dir/../.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
export VCPKG_ROOT="${VCPKG_ROOT:-$root/.devtools/vcpkg}"

if [[ -n "${AETHER_IOS_GAME_IMPORT_GROUP:-}" ]]; then
    import_options=(--flutter-app-group "$AETHER_IOS_GAME_IMPORT_GROUP")
    if [[ -n "${AETHER_IOS_GAME_IMPORT_BUNDLE_ID:-}" ]]; then
        import_options+=(--flutter-bundle-id "$AETHER_IOS_GAME_IMPORT_BUNDLE_ID")
    fi
    if [[ -n "${AETHER_IOS_GAME_IMPORT_HOST_ENTITLEMENTS:-}" ]]; then
        import_options+=(--flutter-host-entitlements "$AETHER_IOS_GAME_IMPORT_HOST_ENTITLEMENTS")
    fi
    python3 "$root/tools/stage_ios_game_import.py" --project "$app_dir/ios/Runner.xcodeproj" "${import_options[@]}"
elif [[ -n "${AETHER_IOS_GAME_IMPORT_BUNDLE_ID:-}${AETHER_IOS_GAME_IMPORT_HOST_ENTITLEMENTS:-}" ]]; then
    echo "Set AETHER_IOS_GAME_IMPORT_GROUP when supplying game import signing settings." >&2
    exit 2
fi

sdk=iphoneos
configuration=""
architectures=(arm64)
for argument in "$@"; do
    case "$argument" in
        --simulator) sdk=iphonesimulator; architectures=(arm64 x86_64) ;;
        --debug) configuration=Debug ;;
        --release|--profile) configuration=Release ;;
    esac
done
if [[ -z "$configuration" ]]; then
    if [[ "$sdk" == iphonesimulator ]]; then configuration=Debug; else configuration=Release; fi
fi

build_root="$root/out/flutter-native/ios/$sdk"
stage="$app_dir/build/aether_ios/$sdk"
if [[ "$configuration" == Release ]]; then stage="$stage/Release"; fi
triplets="$app_dir/native/ios/triplets"
mkdir -p "$stage"
frameworks=()
entisgls_frameworks=()
mages="${AETHERKIRI_ENABLE_MAGES:-OFF}"
advhd="${AETHERKIRI_ENABLE_ADVHD:-OFF}"
artemis="${AETHERKIRI_ENABLE_ARTEMIS_RUNTIME:-OFF}"
metal_provider_fragments="${BUILD_NATIVE_HOST_METAL_PROVIDER_FRAGMENTS:-OFF}"
if [[ "$advhd" == ON || "$artemis" == ON ]]; then metal_provider_fragments=ON; fi
catsystem2="${AETHERKIRI_ENABLE_CATSYSTEM2:-OFF}"
kirikiri_default="$catsystem2"
if [[ "$artemis" == ON ]]; then kirikiri_default=ON; fi
if [[ "$advhd" == ON && "$sdk" == iphonesimulator ]]; then kirikiri_default=ON; fi
kirikiri="${AETHERKIRI_ENABLE_KRKR2:-$kirikiri_default}"
mages_data=""
mages_dependencies=()
mages_install_options=()
ffmpeg='ffmpeg[core,avcodec,avformat,swresample,swscale]'
dependency_cache="$build_root/dependencies"
if [[ "$mages" == ON ]]; then
    # Keep the optional AV dependencies separate from the default iOS package.
    dependency_cache="$build_root/dependencies-mages"
    ffmpeg='ffmpeg[core,avcodec,avformat,swresample,swscale,bink2]'
    mages_dependencies=('sdl3[core]' 'avcpp[core]' libass dav1d libvorbis glm pugixml utfcpp
        unordered-dense concurrentqueue readerwriterqueue boost-circular-buffer toml11)
    mages_install_options=(--recurse)
fi
dependencies="${VCPKG_INSTALLED_DIR:-$dependency_cache}"
if [[ "$mages" == ON ]]; then
    host_triplet=arm64-osx
    if [[ "$(uname -m)" == x86_64 ]]; then host_triplet=x64-osx; fi
    "$VCPKG_ROOT/vcpkg" install --classic --triplet "$host_triplet" \
        --x-install-root="$dependencies" --overlay-triplets="$root/vcpkg/triplets" \
        'glslang[tools]' spirv-cross
fi
entisgls_dependencies=()
if [[ "${AETHERKIRI_ENABLE_ENTISGLS:-OFF}" == ON ]]; then
    entisgls_dependencies=(freetype oniguruma boost-locale)
fi
exhibit_dependencies=()
if [[ "${AETHERKIRI_ENABLE_EXHIBIT:-OFF}" == ON ]]; then
    exhibit_dependencies=(boost-locale freetype libvorbis)
fi
softpal_dependencies=()
if [[ "${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}" == ON ]]; then
    softpal_dependencies=(boost-locale freetype)
fi
system4_dependencies=()
if [[ "${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" == ON ]]; then
    system4_dependencies=(cglm libffi libpng 'libsndfile[core,external-libs]')
fi
kirikiri_dependencies=()
if [[ "$kirikiri" == ON ]]; then
    kirikiri_dependencies=(7zip tinyxml2 unrar libxml2 minizip libsodium highway jxrlib
        'opencv4[core]' boost-locale oniguruma opusfile libgdiplus)
fi
wa2="${AETHERKIRI_ENABLE_WA2:-OFF}"
minori="${AETHERKIRI_ENABLE_MINORI:-OFF}"
bgi="${AETHERKIRI_ENABLE_BGI:-OFF}"
escude="${AETHERKIRI_ENABLE_ESCUDE:-OFF}"
kaguya="${AETHERKIRI_ENABLE_KAGUYA:-OFF}"
systemc="${AETHERKIRI_ENABLE_SYSTEMC:-OFF}"
yuris="${AETHERKIRI_ENABLE_YURIS:-OFF}"
internal_dir="${AETHERKIRI_INTERNAL_DIR:-$root/packages/AetherInternal}"
advhd_dependencies=()
if [[ "$advhd" == ON ]]; then
    if [[ "$sdk" == iphonesimulator && "$kirikiri" != ON ]]; then
        printf '%s\n' 'Flutter iOS Simulator ADVHD requires KiriKiri MotionPlayer on its arm64 slice.' >&2
        exit 1
    fi
    advhd_sdk=arm64
    if [[ "$sdk" == iphonesimulator ]]; then advhd_sdk=x86_64-simulator; fi
    if [[ ! -f "$internal_dir/src/advhd_runtime/CMakeLists.txt" ||
          ! -f "$internal_dir/third_party/emote_sdk/lib/ios/$advhd_sdk/libemotedriver.a" ]]; then
        printf '%s\n' 'Initialize the pinned AetherInternal package and run tools/install_emote_sdk.sh --platform apple from it for Flutter iOS ADVHD.' >&2
        exit 1
    fi
    advhd_dependencies=(boost-locale freetype openssl 'libsndfile[core,external-libs]')
fi
if [[ "$catsystem2" == ON ]]; then
    if [[ "$kirikiri" != ON ]]; then
        printf '%s\n' 'Flutter iOS CatSystem2 requires AETHERKIRI_ENABLE_KRKR2=ON.' >&2
        exit 1
    fi
    catsystem2_sdk=arm64
    if [[ "$sdk" == iphonesimulator ]]; then catsystem2_sdk=x86_64-simulator; fi
    if [[ ! -f "$internal_dir/third_party/emote_sdk/lib/ios/$catsystem2_sdk/libemotedriver.a" ]]; then
        printf '%s\n' 'Initialize the pinned AetherInternal package and run tools/install_emote_sdk.sh --platform apple from it for Flutter iOS CatSystem2.' >&2
        exit 1
    fi
fi
artemis_dependencies=()
if [[ "$artemis" == ON ]]; then
    if [[ "$kirikiri" != ON ]]; then
        printf '%s\n' 'Flutter iOS Artemis requires AETHERKIRI_ENABLE_KRKR2=ON.' >&2
        exit 1
    fi
    if [[ ! -f "$internal_dir/src/artemis/runtime/ArtemisRuntime.cpp" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter iOS Artemis.' >&2
        exit 1
    fi
    artemis_dependencies=('curl[core,openssl]' freetype libvorbis)
fi
bgi_dependencies=()
if [[ "$bgi" == ON ]]; then
    if [[ ! -f "$internal_dir/src/bgi_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter iOS BGI.' >&2
        exit 1
    fi
    bgi_dependencies=(freetype boost-locale openssl)
fi
escude_dependencies=()
if [[ "$escude" == ON ]]; then
    if [[ ! -f "$internal_dir/src/escude_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter iOS Escu:de.' >&2
        exit 1
    fi
    escude_dependencies=(freetype oniguruma openssl)
fi
kaguya_dependencies=()
if [[ "$kaguya" == ON ]]; then
    if [[ ! -f "$internal_dir/src/kaguya_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter iOS KaGuYa.' >&2
        exit 1
    fi
    kaguya_dependencies=(freetype boost-locale)
fi
systemc_dependencies=()
if [[ "$systemc" == ON ]]; then
    if [[ ! -f "$internal_dir/src/systemc_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter iOS SystemC.' >&2
        exit 1
    fi
    systemc_dependencies=(boost-locale freetype)
fi
yuris_dependencies=()
if [[ "$yuris" == ON ]]; then
    if [[ ! -f "$internal_dir/src/yuris_runtime/CMakeLists.txt" ]]; then
        printf '%s\n' 'Initialize the pinned packages/AetherInternal submodule for Flutter iOS YU-RIS.' >&2
        exit 1
    fi
    yuris_dependencies=(boost-locale freetype openssl)
fi
qlie_dependencies=()
if [[ "${AETHERKIRI_ENABLE_QLIE:-OFF}" == ON ]]; then
    qlie_dependencies=(boost-locale openssl freetype libvorbis)
fi
nexas_dependencies=()
if [[ "${AETHERKIRI_ENABLE_NEXAS:-OFF}" == ON ]]; then
    nexas_dependencies=(boost-locale freetype libvorbis stb)
fi
provider_media=OFF
if [[ "${AETHERKIRI_ENABLE_NEXAS:-OFF}" == ON || "$wa2" == ON || "$minori" == ON || "$bgi" == ON || "$escude" == ON || "$kaguya" == ON || "$systemc" == ON || "$yuris" == ON || "$advhd" == ON ]]; then
    provider_media=ON
fi
for arch in "${architectures[@]}"; do
    triplet=arm64-ios-flutter
    if [[ "$sdk" == iphonesimulator ]]; then
        case "$arch" in
            arm64) triplet=arm64-ios-simulator-flutter ;;
            x86_64) triplet=x64-ios-simulator-flutter ;;
        esac
    fi
    catsystem2_slice="$catsystem2"
    catsystem2_dependencies=()
    if [[ "$sdk" == iphonesimulator && "$arch" == arm64 ]]; then
        # The pinned SDK has a simulator archive for x86_64 only.
        catsystem2_slice=OFF
    fi
    if [[ "$catsystem2_slice" == ON ]]; then
        catsystem2_dependencies=(freetype libvorbis openssl)
    fi
    metal_provider_dependencies=()
    if [[ "$metal_provider_fragments" == ON ]]; then
        metal_provider_dependencies=(glslang spirv-cross)
    elif [[ "$catsystem2_slice" == ON || "$bgi" == ON || "$escude" == ON ||
            "$kaguya" == ON || "$systemc" == ON || "$yuris" == ON ]]; then
        # These slices load AetherInternal even with BUILD_NATIVE_HOST_METAL_PROVIDER_FRAGMENTS=OFF.
        frame_effects="$(cmake --log-level=ERROR "-DAetherInternal_DIR=$internal_dir/cmake" \
            -P "$app_dir/native/apple/probe_private_frame_effects.cmake")"
        if [[ "$frame_effects" == ON ]]; then
            metal_provider_dependencies=(glslang spirv-cross)
        fi
    fi
    minori_arguments=()
    if [[ "$minori" == ON ]]; then
        # Minori's pinned CMake checks the SDK name after CMake expands it.
        case "$triplet" in
            arm64-ios-flutter) minori_target=aarch64-apple-ios ;;
            arm64-ios-simulator-flutter) minori_target=aarch64-apple-ios-sim ;;
            x64-ios-simulator-flutter) minori_target=x86_64-apple-ios ;;
        esac
        minori_arguments=("-DAETHERKIRI_RUST_TARGET=$minori_target")
    fi
    build_dir="$build_root/$triplet/$configuration"
    cmake_environment=()
    if [[ "$kirikiri" == ON || "$mages" == ON ]]; then
        # libgdiplus and Impacto use target pkg-config packages.
        pkgconfig="$dependencies/$triplet/lib/pkgconfig:$dependencies/$triplet/share/pkgconfig"
        if [[ "$configuration" == Debug ]]; then
            pkgconfig="$dependencies/$triplet/debug/lib/pkgconfig:$pkgconfig"
        fi
        cmake_environment=(env PKG_CONFIG_PATH= "PKG_CONFIG_LIBDIR=$pkgconfig")
    fi
    "$VCPKG_ROOT/vcpkg" install --classic --triplet "$triplet" \
        --x-install-root="$dependencies" \
        --overlay-ports="$root/vcpkg/ports" --overlay-triplets="$triplets" \
        --overlay-triplets="$root/vcpkg/triplets" \
        ${mages_install_options[@]+"${mages_install_options[@]}"} \
        ${metal_provider_dependencies[@]+"${metal_provider_dependencies[@]}"} \
        ${advhd_dependencies[@]+"${advhd_dependencies[@]}"} \
        nlohmann-json spdlog 'libarchive[aether-unzip]' brotli bzip2 liblzma lz4 zstd zlib \
        "$ffmpeg" openal-soft \
        lua libjpeg-turbo libpng sdl2 'sdl2-image[libjpeg-turbo,libwebp]' \
        'sdl2-mixer[mpg123]' 'sdl2-ttf[harfbuzz]' uchardet \
        ${system4_dependencies[@]+"${system4_dependencies[@]}"} \
        ${entisgls_dependencies[@]+"${entisgls_dependencies[@]}"} \
        ${kirikiri_dependencies[@]+"${kirikiri_dependencies[@]}"} \
        ${catsystem2_dependencies[@]+"${catsystem2_dependencies[@]}"} \
        ${artemis_dependencies[@]+"${artemis_dependencies[@]}"} \
        ${exhibit_dependencies[@]+"${exhibit_dependencies[@]}"} \
        ${softpal_dependencies[@]+"${softpal_dependencies[@]}"} \
        ${bgi_dependencies[@]+"${bgi_dependencies[@]}"} \
        ${escude_dependencies[@]+"${escude_dependencies[@]}"} \
        ${kaguya_dependencies[@]+"${kaguya_dependencies[@]}"} \
        ${systemc_dependencies[@]+"${systemc_dependencies[@]}"} \
        ${qlie_dependencies[@]+"${qlie_dependencies[@]}"} \
        ${nexas_dependencies[@]+"${nexas_dependencies[@]}"} \
        ${yuris_dependencies[@]+"${yuris_dependencies[@]}"} \
        ${mages_dependencies[@]+"${mages_dependencies[@]}"}
    "${cmake_environment[@]+"${cmake_environment[@]}"}" cmake -S "$root" -B "$build_dir" -G Ninja \
        -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_BUILD_TYPE="$configuration" \
        -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES="$arch" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
        -DVCPKG_TARGET_TRIPLET="$triplet" -DVCPKG_INSTALLED_DIR="$dependencies" \
        -DVCPKG_OVERLAY_TRIPLETS="$triplets;$root/vcpkg/triplets" \
        -DVCPKG_MANIFEST_INSTALL=OFF \
        -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_INTERNAL=OFF -DAETHERKIRI_ENABLE_ONSCRIPTER=ON \
        -DAETHERKIRI_ENABLE_SYSTEM3=ON -DAETHERKIRI_ENABLE_XSYSTEM35=ON -DAETHERKIRI_ENABLE_SYSTEMNNN=ON \
        "-DAETHERKIRI_ENABLE_ENTISGLS=${AETHERKIRI_ENABLE_ENTISGLS:-OFF}" \
        "-DAETHERKIRI_ENABLE_N2SYSTEM=${AETHERKIRI_ENABLE_N2SYSTEM:-OFF}" \
        "-DAETHERKIRI_N2SYSTEM_DIR=${AETHERKIRI_N2SYSTEM_DIR:-$root/packages/AetherN2System}" \
        "-DAETHERKIRI_ENABLE_XSYSTEM4=${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" \
        "-DAETHERKIRI_ENABLE_RFVP=${AETHERKIRI_ENABLE_RFVP:-OFF}" \
        "-DAETHERKIRI_ENABLE_SIGLUS=${AETHERKIRI_ENABLE_SIGLUS:-OFF}" \
        "-DAETHERKIRI_ENABLE_EXHIBIT=${AETHERKIRI_ENABLE_EXHIBIT:-OFF}" \
        "-DAETHERKIRI_EXHIBIT_DIR=${AETHERKIRI_EXHIBIT_DIR:-$root/packages/AetherExHIBIT}" \
        "-DAETHERKIRI_ENABLE_QLIE=${AETHERKIRI_ENABLE_QLIE:-OFF}" \
        "-DAETHERKIRI_ELIQ_DIR=${AETHERKIRI_ELIQ_DIR:-$root/packages/AetherELIQ}" \
        "-DAETHERKIRI_ENABLE_NEXAS=${AETHERKIRI_ENABLE_NEXAS:-OFF}" \
        "-DAETHERKIRI_NEXAS_DIR=${AETHERKIRI_NEXAS_DIR:-$root/packages/AetherNeXAS}" \
        "-DAETHERKIRI_ENABLE_SOFTPAL_RUNTIME=${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}" \
        "-DAETHERKIRI_ENABLE_CMVS=${AETHERKIRI_ENABLE_CMVS:-OFF}" \
        "-DAETHERKIRI_ENABLE_MAGES=$mages" \
        "-DAETHERKIRI_ENABLE_MAJIRO=${AETHERKIRI_ENABLE_MAJIRO:-OFF}" \
        "-DAETHERKIRI_ENABLE_KRKR2=$kirikiri" \
        "-DAETHERKIRI_KRKR_DIR=${AETHERKIRI_KRKR_DIR:-$root/packages/AetherKrkr}" \
        "-DAETHERKIRI_ENABLE_CATSYSTEM2=$catsystem2_slice" \
        "-DAETHERKIRI_ENABLE_ARTEMIS_RUNTIME=$artemis" \
        "-DAETHERKIRI_ENABLE_BGI=$bgi" "-DAETHERKIRI_ENABLE_KAGUYA=$kaguya" \
        "-DAETHERKIRI_ENABLE_ESCUDE=$escude" \
        "-DAETHERKIRI_ENABLE_SYSTEMC=$systemc" \
        "-DAETHERKIRI_ENABLE_YURIS=$yuris" \
        "-DAETHERKIRI_INTERNAL_DIR=$internal_dir" \
        "-DBUILD_NATIVE_HOST_KIRIKIRI_METAL=${BUILD_NATIVE_HOST_KIRIKIRI_METAL:-OFF}" \
        "-DBUILD_NATIVE_HOST_METAL_PROVIDER_FRAGMENTS=$metal_provider_fragments" \
        "-DBUILD_NATIVE_HOST_ADVHD=$advhd" \
        "-DAETHERKIRI_ENABLE_WA2=$wa2" "-DAETHERKIRI_ENABLE_MINORI=$minori" \
        "-DBUILD_NATIVE_HOST_PROVIDER_MEDIA=$provider_media" \
        ${minori_arguments[@]+"${minori_arguments[@]}"} \
        -DBUILD_GODOT_EXTENSION=OFF -DBUILD_NATIVE_HOST=ON -DBUILD_FLUTTER_IOS_HOST=ON \
        -DBUILD_NATIVE_HOST_ARCHIVE_IMPORT=ON -DBUILD_NATIVE_HOST_MOVIES=ON -DBUILD_NATIVE_HOST_FLASH=ON \
        -DBUILD_TOOLS=OFF -DENABLE_TESTS=OFF
    "${cmake_environment[@]+"${cmake_environment[@]}"}" cmake --build "$build_dir" \
        --target AetherFlutterNative --parallel "${JOBS:-4}"
    frameworks+=("$build_dir/apps/flutter_app/native/ios/AetherFlutterNative.framework")
    if [[ "$mages" == ON ]]; then
        mages_data="$build_dir/bridge/mages_runtime/mages-data"
    fi
    entisgls_binary="$(cat "$build_dir/entisgls-runtime-path.txt")"
    if [[ -n "$entisgls_binary" ]]; then
        entisgls_frameworks+=("$entisgls_binary")
    fi
done

/usr/bin/ditto "${frameworks[0]}" "$stage/AetherFlutterNative.framework"
rm -rf "$stage/AetherFlutterNative.framework/mages-data"
if [[ -n "$mages_data" ]]; then
    /usr/bin/ditto "$mages_data" "$stage/AetherFlutterNative.framework/mages-data"
fi
if [[ -n "${AETHER_RENPY_SDK:-}" ]]; then
    (cd "$AETHER_RENPY_SDK" && pwd) > "$stage/renpy-runtime-publish.txt"
else
    : > "$stage/renpy-runtime-publish.txt"
fi
if (( ${#frameworks[@]} > 1 )); then
    /usr/bin/lipo -create "${frameworks[@]/%//AetherFlutterNative}" \
        -output "$stage/AetherFlutterNative.framework/AetherFlutterNative"
fi

entisgls_framework=AetherEntisGLS.framework
if [[ ${entisgls_frameworks[0]+defined} ]]; then
    /usr/bin/ditto "$(dirname "${entisgls_frameworks[0]}")" "$stage/$entisgls_framework"
    if (( ${#entisgls_frameworks[@]} > 1 )); then
        /usr/bin/lipo -create "${entisgls_frameworks[@]}" -output "$stage/$entisgls_framework/AetherEntisGLS"
    fi
    printf '%s\n' "$entisgls_framework" > "$stage/entisgls-runtime.txt"
else
    : > "$stage/entisgls-runtime.txt"
fi

cd "$app_dir"
"$flutter_bin" build ios "$@"
