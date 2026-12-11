#!/usr/bin/env bash
set -euo pipefail

app_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app_dir/../.." && pwd)"
flutter_bin="${FLUTTER_BIN:-flutter}"
export VCPKG_ROOT="${VCPKG_ROOT:-$root/.devtools/vcpkg}"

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
dependencies="${VCPKG_INSTALLED_DIR:-$build_root/dependencies}"
stage="$app_dir/build/aether_ios/$sdk"
triplets="$app_dir/native/ios/triplets"
mkdir -p "$stage"
frameworks=()
entisgls_frameworks=()
entisgls_dependencies=()
if [[ "${AETHERKIRI_ENABLE_ENTISGLS:-OFF}" == ON ]]; then
    entisgls_dependencies=(freetype oniguruma boost-locale)
fi
system4_dependencies=()
if [[ "${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" == ON ]]; then
    system4_dependencies=(cglm libffi libpng 'libsndfile[core,external-libs]')
fi
for arch in "${architectures[@]}"; do
    triplet=arm64-ios-flutter
    if [[ "$sdk" == iphonesimulator ]]; then
        case "$arch" in
            arm64) triplet=arm64-ios-simulator-flutter ;;
            x86_64) triplet=x64-ios-simulator-flutter ;;
        esac
    fi
    build_dir="$build_root/$triplet/$configuration"
    "$VCPKG_ROOT/vcpkg" install --classic --triplet "$triplet" \
        --x-install-root="$dependencies" \
        --overlay-ports="$root/vcpkg/ports" --overlay-triplets="$triplets" \
        --overlay-triplets="$root/vcpkg/triplets" \
        nlohmann-json spdlog 'libarchive[aether-unzip]' brotli bzip2 liblzma lz4 zstd zlib \
        'ffmpeg[core,avcodec,avformat,swresample,swscale]' openal-soft \
        lua libjpeg-turbo libpng sdl2 'sdl2-image[libjpeg-turbo,libwebp]' \
        'sdl2-mixer[mpg123]' 'sdl2-ttf[harfbuzz]' uchardet \
        ${system4_dependencies[@]+"${system4_dependencies[@]}"} \
        ${entisgls_dependencies[@]+"${entisgls_dependencies[@]}"}
    cmake -S "$root" -B "$build_dir" -G Ninja \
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
        "-DAETHERKIRI_ENABLE_XSYSTEM4=${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" \
        "-DAETHERKIRI_ENABLE_RFVP=${AETHERKIRI_ENABLE_RFVP:-OFF}" \
        -DBUILD_GODOT_EXTENSION=OFF -DBUILD_NATIVE_HOST=ON -DBUILD_FLUTTER_IOS_HOST=ON \
        -DBUILD_NATIVE_HOST_ARCHIVE_IMPORT=ON -DBUILD_NATIVE_HOST_MOVIES=ON -DBUILD_NATIVE_HOST_FLASH=ON \
        -DBUILD_TOOLS=OFF -DENABLE_TESTS=OFF
    cmake --build "$build_dir" --target AetherFlutterNative --parallel "${JOBS:-4}"
    frameworks+=("$build_dir/apps/flutter_app/native/ios/AetherFlutterNative.framework")
    entisgls_binary="$(cat "$build_dir/entisgls-runtime-path.txt")"
    if [[ -n "$entisgls_binary" ]]; then
        entisgls_frameworks+=("$entisgls_binary")
    fi
done

/usr/bin/ditto "${frameworks[0]}" "$stage/AetherFlutterNative.framework"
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
