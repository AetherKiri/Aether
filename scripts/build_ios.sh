#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BUILD_TYPE="debug"
SIMULATOR=false
SIMULATOR_ARCH="${IOS_SIMULATOR_ARCH:-x86_64}"
PACKAGE_IPA=false
for arg in "$@"; do
    case "$arg" in
        debug|release|Debug|Release) BUILD_TYPE="$arg" ;;
        --simulator) SIMULATOR=true ;;
        --simulator-arch=*) SIMULATOR_ARCH="${arg#*=}" ;;
        --package-ipa|--unsigned-ipa|--ipa) PACKAGE_IPA=true ;;
        *) echo "[WARN] Unknown iOS build argument ignored: $arg" ;;
    esac
done

BUILD_TYPE_LOWER="$(echo "$BUILD_TYPE" | tr '[:upper:]' '[:lower:]')"
BUILD_TYPE_CAP="$(echo "${BUILD_TYPE_LOWER:0:1}" | tr '[:lower:]' '[:upper:]')${BUILD_TYPE_LOWER:1}"

if [[ "$SIMULATOR" == true ]]; then
    if [[ "$SIMULATOR_ARCH" == "x86_64" || "$SIMULATOR_ARCH" == "x64" ]]; then
        SIMULATOR_ARCH="x86_64"
        CMAKE_CONFIG_PRESET="iOS Simulator x64 Debug Config"
        CMAKE_BUILD_PRESET="iOS Simulator x64 Debug Build"
        CMAKE_BUILD_DIR="$PROJECT_ROOT/out/ios-simulator-x64/debug"
        GODOT_TRIPLET_DIR="ios-simulator-x64/debug"
        VCPKG_TRIPLET_DIR="x64-ios-simulator"
    elif [[ "$SIMULATOR_ARCH" == "arm64" ]]; then
        CMAKE_CONFIG_PRESET="iOS Simulator Debug Config"
        CMAKE_BUILD_PRESET="iOS Simulator Debug Build"
        CMAKE_BUILD_DIR="$PROJECT_ROOT/out/ios-simulator/debug"
        GODOT_TRIPLET_DIR="ios-simulator/debug"
        VCPKG_TRIPLET_DIR="arm64-ios-simulator"
    else
        echo "Error: Invalid simulator arch '$SIMULATOR_ARCH'. Use x86_64 or arm64." >&2
        exit 1
    fi
else
    CMAKE_CONFIG_PRESET="iOS ${BUILD_TYPE_CAP} Config"
    CMAKE_BUILD_PRESET="iOS ${BUILD_TYPE_CAP} Build"
    CMAKE_BUILD_DIR="$PROJECT_ROOT/out/ios/$BUILD_TYPE_LOWER"
    GODOT_TRIPLET_DIR="ios/$BUILD_TYPE_LOWER"
    VCPKG_TRIPLET_DIR="arm64-ios"
fi

GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
GODOT_EXPORT_TEMPLATE="${GODOT_EXPORT_TEMPLATE:-$HOME/Library/Application Support/Godot/export_templates/4.7.2.stable/ios.zip}"
if [[ "$PACKAGE_IPA" == true ]]; then
    if [[ "$SIMULATOR" == true ]]; then
        echo "Error: --package-ipa requires an iOS device build." >&2
        exit 1
    fi
    if [[ ! -x "$GODOT_BIN" ]]; then
        echo "Error: --package-ipa requires Godot at $GODOT_BIN. Set GODOT_BIN to the editor executable." >&2
        exit 1
    fi
    if [[ ! -f "$GODOT_EXPORT_TEMPLATE" ]]; then
        echo "Error: --package-ipa requires the Godot iOS export template at $GODOT_EXPORT_TEMPLATE." >&2
        exit 1
    fi
fi
GODOT_APP_DIR="$PROJECT_ROOT/apps/godot_app"
GODOT_BIN_DIR="$GODOT_APP_DIR/bin/$GODOT_TRIPLET_DIR"
RUNTIME_CJK_FONT_SOURCE="$GODOT_APP_DIR/assets/fonts/aetherkiri-runtime-cjk.otf"
RUNTIME_SYMBOL_FONT_SOURCE="$GODOT_APP_DIR/assets/fonts/aetherkiri-runtime-symbols.ttf"
PARALLEL_JOBS="${JOBS:-8}"
FORCE_LOAD_PLUGIN_ARCHIVES=(
    "libSDL2.a"
    "libkrkr2plugin.a"
    "libextkagparser.a"
    "libkagparserex.a"
    "liblayerExDraw.a"
    "libmotionplayer.a"
    "libpsbfile.a"
    "libpsdfile.a"
    "libpsdparse.a"
)
FORCE_LOAD_PLUGIN_SOURCES=(
    "packages/AetherKrkr/plugins/libkrkr2plugin.a"
    "packages/AetherKrkr/plugins/extkagparser/libextkagparser.a"
    "packages/AetherKrkr/plugins/kagparserex/libkagparserex.a"
    "packages/AetherKrkr/plugins/layerex_draw/liblayerExDraw.a"
    "packages/AetherKrkr/plugins/motionplayer/libmotionplayer.a"
    "packages/AetherKrkr/plugins/psbfile/libpsbfile.a"
    "packages/AetherKrkr/plugins/psdfile/libpsdfile.a"
    "packages/AetherKrkr/plugins/psdfile/psdparse/psdparse/libpsdparse.a"
)
PRIVATE_RUNTIME_ARCHIVE_LISTER="$PROJECT_ROOT/packages/AetherInternal/tools/list_ios_runtime_archives.sh"
if [[ -x "$PRIVATE_RUNTIME_ARCHIVE_LISTER" ]]; then
    private_runtime_target="device"
    if [[ "$SIMULATOR" == true ]]; then
        private_runtime_target="simulator-$SIMULATOR_ARCH"
    fi
    while IFS=$'\t' read -r archive source; do
        if [[ -z "$archive" || -z "$source" ]]; then
            continue
        fi
        FORCE_LOAD_PLUGIN_ARCHIVES+=("$archive")
        FORCE_LOAD_PLUGIN_SOURCES+=("$source")
    done < <("$PRIVATE_RUNTIME_ARCHIVE_LISTER" "$private_runtime_target")
fi
IOS_SDK_COMPAT_ARCHIVE="libios_sdk_compat_symbols.a"

ensure_vcpkg() {
    if [[ -f "$PROJECT_ROOT/.devtools/vcpkg/.vcpkg-root" ]]; then
        export VCPKG_ROOT="$PROJECT_ROOT/.devtools/vcpkg"
    elif [[ -n "${VCPKG_ROOT:-}" && -f "$VCPKG_ROOT/.vcpkg-root" ]]; then
        export VCPKG_ROOT
    else
        echo "[INFO] vcpkg not found. Automatically setting up vcpkg in .devtools/vcpkg..."
        mkdir -p "$PROJECT_ROOT/.devtools"
        rm -rf "$PROJECT_ROOT/.devtools/vcpkg"
        git clone https://github.com/microsoft/vcpkg.git "$PROJECT_ROOT/.devtools/vcpkg"
        (cd "$PROJECT_ROOT/.devtools/vcpkg" && ./bootstrap-vcpkg.sh -disableMetrics)
        export VCPKG_ROOT="$PROJECT_ROOT/.devtools/vcpkg"
    fi

    if [[ ! -x "$VCPKG_ROOT/vcpkg" ]]; then
        if [[ -x "$VCPKG_ROOT/bootstrap-vcpkg.sh" ]]; then
            echo "[INFO] vcpkg binary missing. Bootstrapping existing vcpkg tree..."
            (cd "$VCPKG_ROOT" && ./bootstrap-vcpkg.sh -disableMetrics)
        else
            echo "[INFO] vcpkg tree is incomplete. Recreating .devtools/vcpkg..."
            mkdir -p "$PROJECT_ROOT/.devtools"
            rm -rf "$PROJECT_ROOT/.devtools/vcpkg"
            git clone https://github.com/microsoft/vcpkg.git "$PROJECT_ROOT/.devtools/vcpkg"
            (cd "$PROJECT_ROOT/.devtools/vcpkg" && ./bootstrap-vcpkg.sh -disableMetrics)
            export VCPKG_ROOT="$PROJECT_ROOT/.devtools/vcpkg"
        fi
    fi
}

ensure_host_rust() {
    # Cargo resolves rustc by bare command name from PATH at build time, so a
    # Homebrew rust shadowing the rustup proxies links Minori against a
    # different std than Siglus (which pins its own toolchain) and the final
    # extension link fails with duplicate _rust_eh_personality symbols. Pin
    # the whole build to one toolchain by prepending the rustup-resolved bin
    # directory (same normalization build_android.sh applies).
    if [[ -n "${CARGO:-}" ]]; then
        local cargo_dir
        cargo_dir="$(dirname "$CARGO")"
        case ":$PATH:" in
            *":$cargo_dir:"*) ;;
            *) export PATH="$cargo_dir:$PATH" ;;
        esac
        return 0
    fi
    command -v rustup >/dev/null || return 0
    local rustc_bin
    rustc_bin="$(rustup which rustc 2>/dev/null || true)"
    [[ -n "$rustc_bin" && -x "$rustc_bin" ]] || return 0
    local toolchain_bin
    toolchain_bin="$(dirname "$rustc_bin")"
    [[ -x "$toolchain_bin/cargo" ]] || return 0
    case ":$PATH:" in
        *":$toolchain_bin:"*) ;;
        *) export PATH="$toolchain_bin:$PATH" ;;
    esac
}

ensure_vcpkg
ensure_host_rust

command -v cmake >/dev/null
NINJA_BIN="${CMAKE_MAKE_PROGRAM:-$(command -v ninja || command -v ninja-build || true)}"
if [[ -z "$NINJA_BIN" ]]; then
    echo "Error: Ninja build tool not found. Install ninja and ensure it is available in PATH." >&2
    exit 1
fi
export CMAKE_MAKE_PROGRAM="$NINJA_BIN"

preflight_simulator_template_arch() {
    local arch="$1"
    local template="$2"
    local tmpdir
    local libgodot
    local info

    if [[ ! -f "$template" ]]; then
        return
    fi

    tmpdir="$(mktemp -d /tmp/aetherkiri-ios-template.XXXXXX)"
    libgodot="$tmpdir/libgodot.ios.debug.xcframework/ios-arm64_x86_64-simulator/libgodot.a"
    unzip -q "$template" \
        'libgodot.ios.debug.xcframework/ios-arm64_x86_64-simulator/libgodot.a' \
        -d "$tmpdir"
    info="$(lipo -archs "$libgodot" 2>/dev/null || true)"
    rm -rf "$tmpdir"

    if [[ " $info " != *" $arch "* ]]; then
        echo "Error: Godot iOS simulator export template does not contain '$arch'." >&2
        echo "       $template" >&2
        echo "       architectures: ${info:-unknown}" >&2
        echo "       Install or build a Godot export template with an $arch simulator slice, or use --simulator-arch=x86_64." >&2
        exit 1
    fi
}

if [[ "$SIMULATOR" == true ]]; then
    preflight_simulator_template_arch "$SIMULATOR_ARCH" "$GODOT_EXPORT_TEMPLATE"
fi

resolve_ios_godot_cpp_lib() {
    local triplet_root="$1"
    local arch="$2"
    local build_type="$3"
    local config_name="release"
    local config_upper="RELEASE"
    if [[ "$build_type" == "debug" ]]; then
        config_name="debug"
        config_upper="DEBUG"
    fi

    local config_file="$triplet_root/share/unofficial-godot-cpp/unofficial-godot-cpp-config-$config_name.cmake"
    local location=""
    if [[ -f "$config_file" ]]; then
        location="$(sed -n "s|.*IMPORTED_LOCATION_${config_upper} \"\\(.*\\)\".*|\\1|p" "$config_file" | head -n 1)"
        location="${location//\$\{_IMPORT_PREFIX\}/$triplet_root}"
        if [[ -n "$location" && -f "$location" ]]; then
            printf '%s\n' "$location"
            return 0
        fi
    fi

    local search_dirs=()
    if [[ "$build_type" == "debug" ]]; then
        search_dirs+=("$triplet_root/debug/lib" "$triplet_root/lib")
    else
        search_dirs+=("$triplet_root/lib" "$triplet_root/debug/lib")
    fi

    local dir
    local found
    for dir in "${search_dirs[@]}"; do
        [[ -d "$dir" ]] || continue
        found="$(find "$dir" -maxdepth 1 -name "libgodot-cpp.ios.*.$arch.a" -print -quit 2>/dev/null || true)"
        if [[ -n "$found" ]]; then
            printf '%s\n' "$found"
            return 0
        fi
    done

    return 1
}

build_ios_sdk_compat_archive() {
    local output="$1"
    local triplet="$2"
    local arch="arm64"
    local sdk="iphoneos"
    local min_flag="-mios-version-min=${IOS_MIN_VERSION:-16.0}"
    local work_dir="$CMAKE_BUILD_DIR/ios_sdk_compat"
    local source="$work_dir/ios_sdk_compat_symbols.mm"
    local object="$work_dir/ios_sdk_compat_symbols.o"

    if [[ "$triplet" == "x64-ios-simulator" ]]; then
        arch="x86_64"
        sdk="iphonesimulator"
        min_flag="-mios-simulator-version-min=${IOS_MIN_VERSION:-16.0}"
    elif [[ "$triplet" == "arm64-ios-simulator" ]]; then
        sdk="iphonesimulator"
        min_flag="-mios-simulator-version-min=${IOS_MIN_VERSION:-16.0}"
    fi

    mkdir -p "$work_dir"
    cat > "$source" <<'EOF'
#import <Foundation/Foundation.h>
#include <stddef.h>

extern "C" {
struct hid_device_;
struct hid_device_info;

extern "C" __attribute__((weak, visibility("default"))) NSString * const CADynamicRangeAutomatic = @"CADynamicRangeAutomatic";
extern "C" __attribute__((weak, visibility("default"))) NSString * const CADynamicRangeConstrainedHigh = @"CADynamicRangeConstrainedHigh";
extern "C" __attribute__((weak, visibility("default"))) NSString * const CADynamicRangeHigh = @"CADynamicRangeHigh";
extern "C" __attribute__((weak, visibility("default"))) NSString * const CADynamicRangeStandard = @"CADynamicRangeStandard";
extern "C" __attribute__((weak, visibility("default"))) NSString * const MTLLogStateErrorDomain = @"MTLLogStateErrorDomain";
extern "C" __attribute__((weak, visibility("default"))) NSString * const MTLTensorDomain = @"MTLTensorDomain";
extern "C" __attribute__((weak, visibility("default"))) NSString * const NSDeviceCertificationiPhonePerformanceGaming = @"NSDeviceCertificationiPhonePerformanceGaming";
extern "C" __attribute__((weak, visibility("default"))) NSString * const NSProcessInfoPerformanceProfileDidChangeNotification = @"NSProcessInfoPerformanceProfileDidChangeNotification";
extern "C" __attribute__((weak, visibility("default"))) NSString * const NSProcessPerformanceProfileDefault = @"NSProcessPerformanceProfileDefault";
extern "C" __attribute__((weak, visibility("default"))) NSString * const NSProcessPerformanceProfileSustained = @"NSProcessPerformanceProfileSustained";

// Godot 4.7's SDL HID wrapper references APIs newer than the iOS SDL backend
// bundled by this branch. Keep the unsupported queries as weak fallbacks so a
// future SDL implementation can replace them without creating duplicate symbols.
extern "C" __attribute__((weak, visibility("default"))) struct hid_device_info *PLATFORM_hid_get_device_info(struct hid_device_ *) {
    return nullptr;
}
extern "C" __attribute__((weak, visibility("default"))) int PLATFORM_hid_get_input_report(struct hid_device_ *, unsigned char *, size_t) {
    return -1;
}
extern "C" __attribute__((weak, visibility("default"))) int PLATFORM_hid_get_report_descriptor(struct hid_device_ *, unsigned char *, size_t) {
    return -1;
}
}
EOF

    xcrun --sdk "$sdk" clang++ -arch "$arch" "$min_flag" -fobjc-arc -c "$source" -o "$object"
    libtool -static -o "$output" "$object"
}

ios_vcpkg_library_dir() {
    local triplet_root="$CMAKE_BUILD_DIR/vcpkg_installed/$1"
    if [[ "$BUILD_TYPE_LOWER" == "debug" && -d "$triplet_root/debug/lib" ]]; then
        printf '%s\n' "$triplet_root/debug/lib"
    else
        printf '%s\n' "$triplet_root/lib"
    fi
}

resolve_ios_sdl2_archive() {
    local lib_dir
    lib_dir="$(ios_vcpkg_library_dir "$1")"
    # SDL2's Apple static target uses a "d" postfix in Debug. Keep using
    # the archive from the dependency directory selected for this build.
    if [[ "$lib_dir" == */debug/lib && -f "$lib_dir/libSDL2d.a" ]]; then
        printf '%s\n' "$lib_dir/libSDL2d.a"
    elif [[ -f "$lib_dir/libSDL2.a" ]]; then
        printf '%s\n' "$lib_dir/libSDL2.a"
    else
        echo "Error: missing SDL2 static archive in $lib_dir (expected libSDL2.a or Debug libSDL2d.a)." >&2
        return 1
    fi
}

isolate_ios_runtime_sdl() {
    local destination="$1"
    # Godot 4.7 embeds SDL3, whose SDL_InitSubSystem has a different return
    # contract from SDL2. Static linking must not merge the two implementations.
    if ! command -v llvm-objcopy >/dev/null 2>&1 && \
       [[ ! -x /opt/homebrew/opt/llvm/bin/llvm-objcopy ]] && \
       [[ ! -x /usr/local/opt/llvm/bin/llvm-objcopy ]]; then
        if ! command -v brew >/dev/null 2>&1; then
            echo "Error: SDL2 isolation requires LLVM (llvm-objcopy and llvm-nm)." >&2
            exit 1
        fi
        brew install llvm
    fi
    python3 "$PROJECT_ROOT/tools/isolate_ios_sdl.py" \
        --sdl-archive "$IOS_SDL2_ARCHIVE" \
        --directory "$destination"
}

combine_ios_static_extension() {
    local output="$1"
    local triplet="$2"
    local vcpkg_triplet_root="$CMAKE_BUILD_DIR/vcpkg_installed/$triplet"
    local vcpkg_lib_dir
    vcpkg_lib_dir="$(ios_vcpkg_library_dir "$triplet")"
    local cubism_package_root="${AETHERKIRI_INTERNAL_DIR:-$PROJECT_ROOT/packages/AetherInternal}"
    local cubism_core_lib="$cubism_package_root/third_party/cubism/Core/lib/ios/Release-iphoneos/libLive2DCubismCore.a"
    local godot_cpp_arch="arm64"
    local godot_cpp_lib=""
    local rfvp_rust_target="aarch64-apple-ios"
    local libs=(
        "$CMAKE_BUILD_DIR/bridge/godot_extension/libaether_kiri_godot.a"
        "$CMAKE_BUILD_DIR/bridge/onscripter_runtime/libaether_onscripter_runtime.a"
        "$CMAKE_BUILD_DIR/bridge/xsystem4_runtime/libaether_xsystem4_runtime.a"
        "$CMAKE_BUILD_DIR/bridge/xsystem4_runtime/libsys4/libsys4.a"
        "$CMAKE_BUILD_DIR/abi/libengine_api.a"
        "$CMAKE_BUILD_DIR/bridge/krkr2_runtime/libaether_krkr2_runtime.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/base/libcore_base_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/environ/libcore_environ_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/extension/libcore_extension_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/movie/libcore_movie_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/plugin/libcore_plugin_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/sound/libcore_sound_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/tjs2/libtjs2.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/utils/libcore_utils_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/visual/libcore_visual_module.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/core/visual/simd/libtvpgl_simd.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/libkrkr2plugin.a"
        # krkr2plugin links the Hxv4 provider as a static dependency, but
        # static archives do not contain their dependent archive members.
        # Merge it explicitly so pluginAnchors.cpp's registration symbol is
        # present in the archive consumed by Godot's iOS exporter.
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/Crypt/hxv4/libhxv4_decoder.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/extkagparser/libextkagparser.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/kagparserex/libkagparserex.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/layerex_draw/liblayerExDraw.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/motionplayer/libmotionplayer.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/psbfile/libpsbfile.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/psdfile/libpsdfile.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/psdfile/psdparse/psdparse/libpsdparse.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/plugins/libCubismFramework.a"
        "$CMAKE_BUILD_DIR/packages/AetherKrkr/external/libbpg/liblibbpg.a"
    )

    local siglus_runtime_lib="$CMAKE_BUILD_DIR/bridge/siglus_runtime/libaether_siglus_runtime.a"
    if [[ -f "$siglus_runtime_lib" ]]; then
        libs+=("$siglus_runtime_lib")
    fi
    while IFS= read -r siglus_launcher_lib; do
        if [[ -n "$siglus_launcher_lib" && -f "$siglus_launcher_lib" ]]; then
            libs+=("$siglus_launcher_lib")
        fi
    done < <(find "$CMAKE_BUILD_DIR/siglus-rs-target" -name 'libgame_launcher.a' 2>/dev/null || true)

    if [[ "$triplet" == "x64-ios-simulator" ]]; then
        godot_cpp_arch="x86_64"
        rfvp_rust_target="x86_64-apple-ios"
        cubism_core_lib="$cubism_package_root/third_party/cubism/Core/lib/ios/Release-iphonesimulator-x86_64/libLive2DCubismCore.a"
    elif [[ "$triplet" == "arm64-ios-simulator" ]]; then
        rfvp_rust_target="aarch64-apple-ios-sim"
        cubism_core_lib="$cubism_package_root/third_party/cubism/Core/lib/ios/Release-iphonesimulator-arm64/libLive2DCubismCore.a"
    fi
    godot_cpp_lib="$(resolve_ios_godot_cpp_lib "$vcpkg_triplet_root" "$godot_cpp_arch" "$BUILD_TYPE_LOWER" || true)"
    if [[ ! -f "$godot_cpp_lib" ]]; then
        echo "Error: missing Godot C++ iOS archive for $BUILD_TYPE_LOWER build ($godot_cpp_arch)." >&2
        echo "       Expected an archive matching: $vcpkg_triplet_root/{lib,debug/lib}/libgodot-cpp.ios.*.$godot_cpp_arch.a" >&2
        exit 1
    fi
    libs=("$godot_cpp_lib" "${libs[@]}")
    libs+=("$cubism_core_lib")
    if [[ -f "$CMAKE_BUILD_DIR/bridge/rfvp_runtime/libaether_rfvp_runtime.a" ]]; then
        libs+=(
            "$CMAKE_BUILD_DIR/bridge/rfvp_runtime/libaether_rfvp_runtime.a"
            "$CMAKE_BUILD_DIR/bridge/rfvp_runtime/prepared/target/$rfvp_rust_target/$BUILD_TYPE_LOWER/librfvp.a"
        )
    fi

    while IFS= read -r lib; do
        libs+=("$lib")
    done < <(find "$vcpkg_lib_dir" -maxdepth 1 -name 'lib*.a' \
        ! -name 'libgodot-cpp*.a' \
        ! -name 'libSDL2main.a' \
        ! -name 'libSDL2maind.a' \
        ! -name 'libSDL3.a' \
        ! -name 'libSDL3_ttf.a' \
        ! -name 'libSDL3_mixer.a' | sort)

    # Some vcpkg ports (e.g. tiff on iOS) install static libraries as
    # <name>.framework bundles instead of lib<name>.a. Merge their archive
    # binaries too, otherwise consumers of those ports fail to link.
    while IFS= read -r framework; do
        fw_name="$(basename "$framework" .framework)"
        fw_binary="$framework/Versions/Current/$fw_name"
        if [[ ! -e "$fw_binary" ]]; then
            fw_binary="$framework/$fw_name"
        fi
        if [[ -f "$fw_binary" && "$(head -c 8 "$fw_binary" 2>/dev/null)" == '!<arch>'* ]]; then
            libs+=("$fw_binary")
        else
            echo "warning: skipping non-static framework: $framework" >&2
        fi
    done < <(find "$vcpkg_lib_dir" -maxdepth 1 -name '*.framework' | sort)

    # Embedded MAGES uses Godot's platform services and has no SDL3 runtime.
    # libSDL3.a stays excluded from the dependency sweep above.
    local mages_impacto_dir="$CMAKE_BUILD_DIR/aethermages-impacto"
    if [[ -f "$CMAKE_BUILD_DIR/bridge/mages_runtime/libaether_mages_runtime.a" &&
          ! -f "$mages_impacto_dir/libimpacto.a" ]]; then
        echo "Error: MAGES provider was built but its libimpacto.a engine archive is missing." >&2
        exit 1
    fi
    if [[ -f "$mages_impacto_dir/libimpacto.a" ]]; then
        libs+=(
            "$mages_impacto_dir/libimpacto.a"
            "$CMAKE_BUILD_DIR/bridge/mages_runtime/libaether_mages_runtime.a"
            "$mages_impacto_dir/libclHCA.a"
            "$mages_impacto_dir/libminilua.a"
            "$mages_impacto_dir/libpcg.a"
            "$mages_impacto_dir/libsquish.a"
            "$mages_impacto_dir/libmspack.a"
        )
        local atrac9_lib="$CMAKE_BUILD_DIR/_deps/libatrac9-build/libatrac9.a"
        if [[ -f "$atrac9_lib" ]]; then
            libs+=("$atrac9_lib")
        fi
    fi

    local existing_libs=()
    local lib
    for lib in "${libs[@]}"; do
        if [[ -f "$lib" ]]; then
            existing_libs+=("$lib")
        else
            echo "warning: skipping missing optional static library: $lib" >&2
        fi
    done

    # Debug objects and the symbol table together can push a member past 4 GiB.
    # Force 64-bit member offsets even when libtool estimates a smaller archive.
    (
        local tmp_dir
        tmp_dir="$(mktemp -d "${output}.XXXXXX")"
        trap 'rm -f "$tmp_dir/extension.a"; rmdir "$tmp_dir"' EXIT
        libtool -static -toc64 -no_warning_for_no_symbols -o "$tmp_dir/extension.a" "${existing_libs[@]}" &&
            mv -f "$tmp_dir/extension.a" "$output"
    )
}

stage_force_load_plugin_archives() {
    local destination="$1"
    local source
    local resolved
    mkdir -p "$destination"
    # Xcode force-loads this canonical filename for every configuration.
    cp -f "$IOS_SDL2_ARCHIVE" "$destination/libSDL2.a"
    for source in "${FORCE_LOAD_PLUGIN_SOURCES[@]}"; do
        resolved="$source"
        if [[ ! -f "$resolved" ]]; then
            resolved="$CMAKE_BUILD_DIR/$source"
        fi
        if [[ ! -f "$resolved" ]]; then
            resolved="$PROJECT_ROOT/$source"
        fi
        cp -f "$resolved" "$destination/" 2>/dev/null || true
    done
}

verify_exported_simulator_template_arch() {
    local export_root="$1"
    local arch="$2"
    local libgodot="$export_root/Aether.xcframework/ios-arm64_x86_64-simulator/libgodot.a"
    local info

    if [[ ! -f "$libgodot" ]]; then
        echo "Error: exported Godot simulator template is missing: $libgodot" >&2
        exit 1
    fi

    info="$(lipo -archs "$libgodot" 2>/dev/null || true)"
    if [[ " $info " != *" $arch "* ]]; then
        echo "Error: Godot iOS simulator export template does not contain '$arch'." >&2
        echo "       $libgodot" >&2
        echo "       architectures: ${info:-unknown}" >&2
        echo "       Install or build a Godot export template with an $arch simulator slice, or use --simulator-arch=x86_64." >&2
        exit 1
    fi
}

stage_ios_runtime_fonts() {
    local export_root="$1"
    local app_source_dir="$export_root/Aether"
    local font_dir="$app_source_dir/fonts"

    mkdir -p "$font_dir"
    if [[ -f "$RUNTIME_CJK_FONT_SOURCE" ]]; then
        cp -f "$RUNTIME_CJK_FONT_SOURCE" "$app_source_dir/default.otf"
        cp -f "$RUNTIME_CJK_FONT_SOURCE" "$font_dir/default.otf"
    else
        echo "Warning: runtime CJK font missing: $RUNTIME_CJK_FONT_SOURCE" >&2
    fi
    if [[ -f "$RUNTIME_SYMBOL_FONT_SOURCE" ]]; then
        cp -f "$RUNTIME_SYMBOL_FONT_SOURCE" "$font_dir/symbols.ttf"
    else
        echo "Warning: runtime symbol font missing: $RUNTIME_SYMBOL_FONT_SOURCE" >&2
    fi
}

patch_ios_runtime_font_resources() {
    local project_file="$1"
    if [[ ! -f "$project_file" ]]; then
        return
    fi
    if grep -Fq 'A3F001000000000000000002 /* default.otf */' "$project_file"; then
        return
    fi

    perl -0pi -e 's@(/\* Begin PBXBuildFile section \*/\n)@$1\t\tA3F001000000000000000001 /* default.otf in Resources */ = {isa = PBXBuildFile; fileRef = A3F001000000000000000002 /* default.otf */; };\n\t\tA3F001000000000000000003 /* fonts in Resources */ = {isa = PBXBuildFile; fileRef = A3F001000000000000000004 /* fonts */; };\n@' "$project_file"
    perl -0pi -e 's@(/\* Begin PBXFileReference section \*/\n)@$1\t\tA3F001000000000000000002 /* default.otf */ = {isa = PBXFileReference; lastKnownFileType = file; path = default.otf; sourceTree = "<group>"; };\n\t\tA3F001000000000000000004 /* fonts */ = {isa = PBXFileReference; lastKnownFileType = folder; path = fonts; sourceTree = "<group>"; };\n@' "$project_file"
    perl -0pi -e 's@(\t\tD0BCFE4118AEBDA2004A7AAE /\* Aether \*/ = \{\n\t\t\tisa = PBXGroup;\n\t\t\tchildren = \(\n)@$1\t\t\t\tA3F001000000000000000002 /* default.otf */,\n\t\t\t\tA3F001000000000000000004 /* fonts */,\n@' "$project_file"
    perl -0pi -e 's@(\t\tD0BCFE3218AEBDA2004A7AAE /\* Resources \*/ = \{\n\t\t\tisa = PBXResourcesBuildPhase;\n\t\t\tbuildActionMask = 2147483647;\n\t\t\tfiles = \(\n)@$1\t\t\t\tA3F001000000000000000001 /* default.otf in Resources */,\n\t\t\t\tA3F001000000000000000003 /* fonts in Resources */,\n@' "$project_file"
}

patch_ios_export_project() {
    local project_file="$1/project.pbxproj"
    local export_root
    export_root="$(dirname "$1")"
    local dummy_cpp="$export_root/Aether/dummy.cpp"
    local info_plist="$export_root/Aether/Aether-Info.plist"
    local arch="$2"
    local export_build_type="$3"
    local flags
    flags='$(LD_CLASSIC_$(XCODE_VERSION_ACTUAL)) -Wl,-U,_aether_kiri_library_init'
    flags+=" -Wl,-force_load,Aether/bin/ios/$export_build_type/$IOS_SDK_COMPAT_ARCHIVE"
    local archive
    for archive in "${FORCE_LOAD_PLUGIN_ARCHIVES[@]}"; do
        flags+=" -Wl,-force_load,Aether/bin/ios/$export_build_type/$archive"
    done
    flags+=' -liconv -framework Accelerate -framework AudioToolbox -framework AVFAudio -framework AVFoundation -framework AVKit -framework CoreAudio -framework CoreBluetooth -framework CoreHaptics -framework CoreMedia -framework CoreMotion -framework CoreVideo -framework GameController -framework VideoToolbox -framework CoreFoundation -framework CoreGraphics -framework ImageIO -framework QuartzCore -framework Metal -framework MetalKit -framework WebKit -framework OpenGLES -framework Security -framework StoreKit -framework PhotosUI -framework Photos -framework SystemConfiguration -framework MobileCoreServices'

    local platform_sdk="iphoneos"
    if [[ "$SIMULATOR" == true ]]; then platform_sdk="iphonesimulator"; fi
    local platform_sdk_path
    platform_sdk_path="$(xcrun --sdk "$platform_sdk" --show-sdk-path)"
    if [[ -d "$platform_sdk_path/System/Library/Frameworks/MetalFX.framework" ]]; then
        flags+=' -framework MetalFX'
    fi

    if [[ -f "$CMAKE_BUILD_DIR/bridge/n2system_runtime/publish/libaether_n2system_native.a" ]]; then
        # The static extension contains NativeAOT's runtime archives, while
        # Apple's frameworks and Swift compatibility libraries link at app level.
        flags+=' -licucore -lz -lc++ -lobjc -L/usr/lib/swift -lswiftCore -lswiftFoundation -framework CryptoKit -framework Foundation -framework Network -framework GSS'
    fi

    if [[ -f "$project_file" ]]; then
        # Import the template header through a bridging header so its include guard
        # is processed as an include, including when Swift precompiles the bridge.
        if grep -Fq '"Aether/dummy.h"' "$project_file"; then
            echo '#import "dummy.h"' > "$export_root/Aether/Aether-Bridging-Header.h"
            perl -pi -e 's{(SWIFT_OBJC_BRIDGING_HEADER"? = ")Aether/dummy\.h"}{$1Aether/Aether-Bridging-Header.h"}g' "$project_file"
        fi
        FLAGS="$flags" perl -0pi -e 's/("?OTHER_LDFLAGS"?) = "[^"]*";/$1 . " = \"" . $ENV{FLAGS} . "\";"/eg' "$project_file"
        # Automatic signing archives with a development identity first, then
        # Xcode re-signs the exported archive for App Store distribution.
        # Godot's explicit Apple Distribution value conflicts with Automatic.
        perl -0pi -e 's/CODE_SIGN_IDENTITY = "Apple Distribution";/CODE_SIGN_IDENTITY = "Apple Development";/g' "$project_file"
        if [[ "$arch" == "x86_64" ]]; then
            perl -0pi -e 's/ARCHS = "arm64";/ARCHS = "x86_64";/g' "$project_file"
            perl -0pi -e 's/VALID_ARCHS = "arm64 x86_64";/VALID_ARCHS = "x86_64";/g' "$project_file"
        else
            perl -0pi -e 's/ARCHS = "x86_64";/ARCHS = "arm64";/g' "$project_file"
            perl -0pi -e 's/VALID_ARCHS = "x86_64";/VALID_ARCHS = "arm64";/g' "$project_file"
        fi
        stage_ios_runtime_fonts "$export_root"
        patch_ios_runtime_font_resources "$project_file"
    fi
    if [[ -f "$dummy_cpp" ]] && ! grep -Fq '__swift_FORCE_LOAD_$_swift_Builtin_float' "$dummy_cpp"; then
        cat >> "$dummy_cpp" <<'EOF'

extern "C" void aether_kiri_swift_builtin_float_force_load(void) __asm("__swift_FORCE_LOAD_$_swift_Builtin_float");
extern "C" void aether_kiri_swift_builtin_float_force_load(void) {}
EOF
    fi
    if [[ -f "$info_plist" ]]; then
        local bluetooth_purpose
        bluetooth_purpose="Aether uses Bluetooth to connect game controllers that you choose to use."
        /usr/libexec/PlistBuddy -c 'Set :UIFileSharingEnabled true' "$info_plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy -c 'Add :UIFileSharingEnabled bool true' "$info_plist"
        /usr/libexec/PlistBuddy -c 'Set :LSSupportsOpeningDocumentsInPlace true' "$info_plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy -c 'Add :LSSupportsOpeningDocumentsInPlace bool true' "$info_plist"
        /usr/libexec/PlistBuddy -c 'Set :UIStatusBarHidden false' "$info_plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy -c 'Add :UIStatusBarHidden bool false' "$info_plist"
        /usr/libexec/PlistBuddy -c 'Set :UIViewControllerBasedStatusBarAppearance true' "$info_plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy -c 'Add :UIViewControllerBasedStatusBarAppearance bool true' "$info_plist"
        python3 - "$info_plist" <<'PY'
import plistlib
import sys
from pathlib import Path
path = Path(sys.argv[1])
with path.open('rb') as stream:
    plist = plistlib.load(stream)
# Godot's full-screen default makes Stage Manager scale a fixed-size scene.
plist.pop('UIRequiresFullScreen', None)
plist['UISupportedInterfaceOrientations~ipad'] = [
    'UIInterfaceOrientationPortrait',
    'UIInterfaceOrientationPortraitUpsideDown',
    'UIInterfaceOrientationLandscapeLeft',
    'UIInterfaceOrientationLandscapeRight',
]
# Godot emits an empty camera purpose even when its camera module is disabled.
if plist.get('NSCameraUsageDescription') == '':
    del plist['NSCameraUsageDescription']
plist['NSLocalNetworkUsageDescription'] = 'Aether connects to your WebDAV server on the local network to back up and restore game saves.'
# AVKit retains the paused game's preview in system Picture in Picture.
modes = plist.setdefault('UIBackgroundModes', [])
if 'audio' not in modes:
    modes.append('audio')
with path.open('wb') as stream:
    plistlib.dump(plist, stream)
PY
        /usr/libexec/PlistBuddy -c 'Set :SKIncludeConsumableInAppPurchaseHistory true' "$info_plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy -c 'Add :SKIncludeConsumableInAppPurchaseHistory bool true' "$info_plist"
        /usr/libexec/PlistBuddy \
            -c "Set :NSBluetoothAlwaysUsageDescription $bluetooth_purpose" \
            "$info_plist" 2>/dev/null || \
            /usr/libexec/PlistBuddy \
                -c "Add :NSBluetoothAlwaysUsageDescription string $bluetooth_purpose" \
                "$info_plist"
    fi
}

package_ios_unsigned_ipa() {
    local export_dir="$1"
    local build_type_lower="$2"
    local config_cap="Release"
    if [[ "$build_type_lower" == "debug" ]]; then
        config_cap="Debug"
    fi
    local xcodeproj="$export_dir/Aether.xcodeproj"
    if [[ ! -d "$xcodeproj" ]]; then
        echo "Error: Xcode project not found at $xcodeproj" >&2
        return 1
    fi
    if ! command -v xcodebuild >/dev/null 2>&1; then
        echo "Error: xcodebuild not found. Cannot package unsigned .ipa." >&2
        return 1
    fi
    echo "==> Building unsigned iOS App ($config_cap) for Sideloading..."
    mkdir -p "$export_dir/build"
    local derived_data_dir="$export_dir/DerivedData"
    local xcodebuild_args=(
        -project "$xcodeproj" \
        -scheme Aether \
        -configuration "$config_cap" \
        -sdk iphoneos \
        -destination "generic/platform=iOS" \
        -derivedDataPath "$derived_data_dir" \
        CODE_SIGN_IDENTITY="" \
        CODE_SIGNING_REQUIRED=NO \
        CODE_SIGNING_ALLOWED=NO \
        CONFIGURATION_BUILD_DIR="$export_dir/build"
    )
    if [[ "$build_type_lower" == "release" ]]; then
        xcodebuild_args+=(
            DEPLOYMENT_POSTPROCESSING=YES
            STRIP_INSTALLED_PRODUCT=YES
            STRIP_STYLE=all
            COPY_PHASE_STRIP=YES
            GCC_GENERATE_DEBUGGING_SYMBOLS=NO
            STRIP_SWIFT_SYMBOLS=YES
            DEAD_CODE_STRIPPING=YES
            GCC_SYMBOLS_PRIVATE_EXTERN=YES
            UNEXPORTED_SYMBOLS_FILE="$PROJECT_ROOT/cmake/ios_unexported_symbols.txt"
            'OTHER_LDFLAGS=$(inherited) -Wl,-dead_strip'
        )
    else
        xcodebuild_args+=(
            DEPLOYMENT_POSTPROCESSING=NO
            STRIP_INSTALLED_PRODUCT=NO
            COPY_PHASE_STRIP=NO
            GCC_GENERATE_DEBUGGING_SYMBOLS=YES
            DEBUG_INFORMATION_FORMAT=dwarf
        )
    fi
    xcodebuild build "${xcodebuild_args[@]}"

    local app_binary="$export_dir/build/Aether.app/Aether"
    if [[ ! -f "$app_binary" ]]; then
        echo "Error: iOS app executable not found: $app_binary" >&2
        return 1
    fi
    if [[ "$build_type_lower" == "release" ]]; then
        echo "==> Removing non-runtime symbols from iOS Release executable..."
        "$PROJECT_ROOT/tools/strip_runtime_symbols.sh" macho-executable "$app_binary"
    fi
    # The finished app is outside DerivedData. CI will not reuse these Xcode
    # objects, and needs the space before compressing the large Debug binary.
    if [[ "${CI:-}" == "true" ]]; then
        rm -rf "$derived_data_dir"
    fi

    echo "==> Packaging into unsigned .ipa..."
    mkdir -p "$export_dir/Payload"
    rm -rf "$export_dir/Payload/Aether.app" "$export_dir/Aether-${config_cap}-Unsigned.ipa"
    # Rename within the export volume instead of duplicating a multi-GB app.
    mv "$export_dir/build/Aether.app" "$export_dir/Payload/"
    if ! (cd "$export_dir" && zip -qry "Aether-${config_cap}-Unsigned.ipa" Payload); then
        mv "$export_dir/Payload/Aether.app" "$export_dir/build/"
        rm -f "$export_dir/Aether-${config_cap}-Unsigned.ipa"
        return 1
    fi
    rm -rf "$export_dir/Payload" "$export_dir/build"
    echo "Unsigned IPA created: $export_dir/Aether-${config_cap}-Unsigned.ipa"
}

with_ios_only_gdextension() (
    # Subshell variables remain available to EXIT even when errexit unwinds
    # the function after a failed export (bash drops function-local values).
    gdextension_file="$GODOT_APP_DIR/aether_kiri.gdextension"
    backup_file="$(mktemp /tmp/aetherkiri-gdextension.XXXXXX)"

    cp "$gdextension_file" "$backup_file"
    restore_gdextension() {
        trap - EXIT
        cp "$backup_file" "$gdextension_file"
        rm -f "$backup_file"
    }
    trap restore_gdextension EXIT

    awk '
        BEGIN { skip = 0 }
        /^\[dependencies\]/ { skip = 1 }
        /^\[/ && $0 != "[dependencies]" { skip = 0 }
        skip && /^macos\./ { while (getline line && line !~ /^}/) {} ; next }
        !skip || !/^macos\./ { print }
    ' "$backup_file" | grep -v '^macos\.' > "$gdextension_file"

    # Dynamic providers keep their SDK globals isolated from Godot and the
    # statically linked engines. Let Godot add both Link and Embed Frameworks
    # entries, including CodeSignOnCopy, to the generated Xcode project.
    python3 "$PROJECT_ROOT/tools/stage_ios_runtime_frameworks.py" \
        --manifest "$CMAKE_BUILD_DIR/runtime-frameworks-$BUILD_TYPE_LOWER.txt" \
        --project "$GODOT_APP_DIR" --configuration "$BUILD_TYPE_LOWER" \
        --gdextension "$gdextension_file"

    # The macOS editor cannot load the iOS archive. Recovery mode skips
    # editor-side loading without removing target extensions from the export.
    "$GODOT_BIN" --headless --recovery-mode --path "$GODOT_APP_DIR" \
        "$EXPORT_MODE" "$EXPORT_PRESET" "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcodeproj"
)

echo "==> Building native engine and Godot extension"
cmake_config_args=(
    -D "CMAKE_MAKE_PROGRAM=$CMAKE_MAKE_PROGRAM"
    -D "AETHERKIRI_ENABLE_INTERNAL=${AETHERKIRI_ENABLE_INTERNAL:-ON}"
    -D "AETHERKIRI_ENABLE_WA2=${AETHERKIRI_ENABLE_WA2:-ON}"
    -D "AETHERKIRI_LEAFTTT_DIR=${AETHERKIRI_LEAFTTT_DIR:-$PROJECT_ROOT/packages/AetherLeafTtt}"
    -D "AETHERKIRI_ENABLE_FLASH=${AETHERKIRI_ENABLE_FLASH:-ON}"
    -D "AETHERKIRI_ENABLE_LUCA=${AETHERKIRI_ENABLE_LUCA:-OFF}"
    -D "AETHERKIRI_ENABLE_NEXAS=${AETHERKIRI_ENABLE_NEXAS:-OFF}"
    -D "AETHERKIRI_LUCA_DIR=${AETHERKIRI_LUCA_DIR:-$PROJECT_ROOT/packages/AetherLuca}"
    -D "AETHERKIRI_NEXAS_DIR=${AETHERKIRI_NEXAS_DIR:-$PROJECT_ROOT/packages/AetherNeXAS}"
    -D "AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}"
    -D "AETHERKIRI_SOFTPAL_DIR=${AETHERKIRI_SOFTPAL_DIR:-$PROJECT_ROOT/packages/AetherSoftPal}"
    -D "AETHERKIRI_ENABLE_CODE_OBFUSCATION=${AETHERKIRI_ENABLE_CODE_OBFUSCATION:-OFF}"
    -D "AETHERKIRI_OBFUSCATOR_PLUGIN=${AETHERKIRI_OBFUSCATOR_PLUGIN:-}"
    -D "AETHERKIRI_OBFUSCATION_BUILD_ID=${AETHERKIRI_OBFUSCATION_BUILD_ID:-local}"
    -D "AETHERKIRI_ENABLE_RFVP=${AETHERKIRI_ENABLE_RFVP:-OFF}"
    -D "AETHERKIRI_ENABLE_ENTISGLS=${AETHERKIRI_ENABLE_ENTISGLS:-ON}"
)
if [[ -n "${RFVP_CARGO:-}" ]]; then
    cmake_config_args+=(-D "RFVP_CARGO=$RFVP_CARGO")
fi
if [[ -n "${RFVP_RUSTC:-}" ]]; then
    cmake_config_args+=(-D "RFVP_RUSTC=$RFVP_RUSTC")
fi
if [[ "${SKIP_VCPKG_INSTALL:-}" == "1" ]]; then
    if [[ ! -d "$VCPKG_ROOT/installed/$VCPKG_TRIPLET_DIR" ]]; then
        echo "Error: SKIP_VCPKG_INSTALL=1 but prebuilt vcpkg triplet is missing: $VCPKG_ROOT/installed/$VCPKG_TRIPLET_DIR" >&2
        exit 1
    fi
    mkdir -p "$CMAKE_BUILD_DIR"
    rm -rf "$CMAKE_BUILD_DIR/vcpkg_installed"
    ln -s "$VCPKG_ROOT/installed" "$CMAKE_BUILD_DIR/vcpkg_installed"
    cmake_config_args+=(
        -D "VCPKG_MANIFEST_INSTALL=OFF"
        -D "VCPKG_INSTALLED_DIR=$CMAKE_BUILD_DIR/vcpkg_installed"
    )
fi

cmake --preset "$CMAKE_CONFIG_PRESET" --fresh "${cmake_config_args[@]}"
IOS_SDL2_ARCHIVE="$(resolve_ios_sdl2_archive "$VCPKG_TRIPLET_DIR")"
cmake --build --preset "$CMAKE_BUILD_PRESET" -- -j"$PARALLEL_JOBS"

mkdir -p "$GODOT_BIN_DIR"
cp -f "$CMAKE_BUILD_DIR/abi/libengine_api.a" "$GODOT_BIN_DIR/" 2>/dev/null || true
cp -f "$CMAKE_BUILD_DIR/bridge/godot_extension/libaether_kiri_godot.a" "$GODOT_BIN_DIR/" 2>/dev/null || true
build_ios_sdk_compat_archive "$GODOT_BIN_DIR/$IOS_SDK_COMPAT_ARCHIVE" "$VCPKG_TRIPLET_DIR"
stage_force_load_plugin_archives "$GODOT_BIN_DIR"
if [[ -f "$CMAKE_BUILD_DIR/bridge/godot_extension/libaether_kiri_godot.a" ]]; then
    combine_ios_static_extension "$GODOT_BIN_DIR/libaether_kiri_godot.a" "$VCPKG_TRIPLET_DIR"
    # llvm-objcopy writes a second copy of the combined Debug archive. Release
    # compiled objects once libtool has staged it, before that disk usage peak.
    if [[ "$PACKAGE_IPA" == true && "${GITHUB_ACTIONS:-}" == "true" && "$BUILD_TYPE_LOWER" == "debug" && "$SIMULATOR" == false ]]; then
        (cd "$PROJECT_ROOT" && python3 .github/scripts/clean-apple-build-intermediates.py ios-debug-preexport)
    fi
fi
isolate_ios_runtime_sdl "$GODOT_BIN_DIR"
if [[ "$SIMULATOR" == true ]]; then
    GODOT_EXPORT_BIN_DIR="$GODOT_APP_DIR/bin/ios/$BUILD_TYPE_LOWER"
    mkdir -p "$GODOT_EXPORT_BIN_DIR"
    cp -f "$CMAKE_BUILD_DIR/abi/libengine_api.a" "$GODOT_EXPORT_BIN_DIR/" 2>/dev/null || true
    cp -f "$GODOT_BIN_DIR/libaether_kiri_godot.a" "$GODOT_EXPORT_BIN_DIR/" 2>/dev/null || true
    cp -f "$GODOT_BIN_DIR/$IOS_SDK_COMPAT_ARCHIVE" "$GODOT_EXPORT_BIN_DIR/" 2>/dev/null || true
    stage_force_load_plugin_archives "$GODOT_EXPORT_BIN_DIR"
    isolate_ios_runtime_sdl "$GODOT_EXPORT_BIN_DIR"
fi

if [[ ! -x "$GODOT_BIN" ]]; then
    echo "Warning: Godot not found at $GODOT_BIN; native libraries were staged only." >&2
elif [[ ! -f "$GODOT_EXPORT_TEMPLATE" ]]; then
    echo "Warning: Godot iOS export template missing at $GODOT_EXPORT_TEMPLATE; native libraries were staged only." >&2
else
    python3 "$PROJECT_ROOT/tools/stage_godot_guest.py"
    echo "==> Exporting Godot iOS project"
    mkdir -p "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER"
    EXPORT_PRESET="iOS Debug"
    EXPORT_MODE="--export-debug"
    if [[ "$BUILD_TYPE_LOWER" == "release" ]]; then
        EXPORT_PRESET="iOS Release"
        EXPORT_MODE="--export-release"
    fi
    with_ios_only_gdextension
    host_slice="ios-arm64"
    host_arch="arm64"
    host_flags=()
    if [[ "$SIMULATOR" == true ]]; then
        host_slice="ios-arm64_x86_64-simulator"
        host_arch="$SIMULATOR_ARCH"
        host_flags+=(--simulator)
    fi
    python3 "$PROJECT_ROOT/tools/stage_godot_guest.py" --platform ios --arch "$host_arch" --mode "$BUILD_TYPE_LOWER" \
        --output "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcframework/$host_slice/libgodot.a" \
        ${host_flags[@]+"${host_flags[@]}"}
    if [[ "$SIMULATOR" == true ]]; then
        verify_exported_simulator_template_arch "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER" "$SIMULATOR_ARCH"
    fi
    stage_force_load_plugin_archives "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether/bin/ios/$BUILD_TYPE_LOWER"
    cp -f "$GODOT_BIN_DIR/$IOS_SDK_COMPAT_ARCHIVE" "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether/bin/ios/$BUILD_TYPE_LOWER/" 2>/dev/null || true
    isolate_ios_runtime_sdl "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether/bin/ios/$BUILD_TYPE_LOWER"
    PATCH_ARCH="arm64"
    if [[ "$SIMULATOR" == true ]]; then
        PATCH_ARCH="$SIMULATOR_ARCH"
    fi
    patch_ios_export_project "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcodeproj" "$PATCH_ARCH" "$BUILD_TYPE_LOWER"
    python3 "$PROJECT_ROOT/tools/stage_app_icons.py" \
        --ios-project "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcodeproj"
    RENPY_BUNDLE_DIR="${AETHER_RENPY_RUNTIME_DIR:-}"
    if [[ -z "$RENPY_BUNDLE_DIR" ]]; then
        echo "==> Preparing the native Ren'Py iOS runtime"
        RENPY_PLATFORM="ios"
        if [[ "$SIMULATOR" == true ]]; then RENPY_PLATFORM="ios-simulator"; fi
        RENPY_BUNDLE_DIR="$(python3 "$PROJECT_ROOT/tools/prepare_renpy_runtime.py" "$RENPY_PLATFORM" --arch "$PATCH_ARCH" | tail -n 1)"
    fi
    python3 "$PROJECT_ROOT/tools/stage_renpy_ios.py" \
        --project "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcodeproj" --runtime "$RENPY_BUNDLE_DIR"
    python3 "$PROJECT_ROOT/tools/stage_ios_game_import.py" \
        --project "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcodeproj"
    # The exported project now owns its combined plugin archive. Free redundant
    # archives before the Unity frameworks and Xcode build compete for space.
    if [[ "$PACKAGE_IPA" == true && "${GITHUB_ACTIONS:-}" == "true" && "$BUILD_TYPE_LOWER" == "debug" ]]; then
        (cd "$PROJECT_ROOT" && python3 .github/scripts/clean-apple-build-intermediates.py ios-debug-prelink)
    fi
    if [[ "$SIMULATOR" == false ]]; then
        python3 "$PROJECT_ROOT/tools/stage_aether_unity.py" --ios-project "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER/Aether.xcodeproj"
    fi
    if [[ "$PACKAGE_IPA" == true ]]; then
        package_ios_unsigned_ipa "$PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER" "$BUILD_TYPE_LOWER"
    fi
fi

echo "iOS build output: $PROJECT_ROOT/out/godot/ios/$BUILD_TYPE_LOWER"
