#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

BUILD_TYPE="debug"
ABIS="arm64-v8a"
CONFIGURE_ONLY=false
for arg in "$@"; do
    case "$arg" in
        debug|release|Debug|Release) BUILD_TYPE="$arg" ;;
        --abi=*) ABIS="${arg#*=}" ;;
        --configure-only) CONFIGURE_ONLY=true ;;
        *) echo "[WARN] Unknown Android build argument ignored: $arg" ;;
    esac
done

BUILD_TYPE_LOWER="$(echo "$BUILD_TYPE" | tr '[:upper:]' '[:lower:]')"
BUILD_TYPE_CAP="$(echo "${BUILD_TYPE_LOWER:0:1}" | tr '[:lower:]' '[:upper:]')${BUILD_TYPE_LOWER:1}"

if [[ "$BUILD_TYPE_LOWER" != "debug" && "$BUILD_TYPE_LOWER" != "release" ]]; then
    echo "Error: Invalid build type '$BUILD_TYPE'. Use 'debug' or 'release'." >&2
    exit 1
fi

ANDROID_HOME="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
GODOT_BIN="${GODOT_BIN:-/Applications/Godot.app/Contents/MacOS/Godot}"
GODOT_TEMPLATE_DIR="${GODOT_TEMPLATE_DIR:-$HOME/Library/Application Support/Godot/export_templates/4.7.2.stable}"
GODOT_APP_DIR="$PROJECT_ROOT/apps/godot_app"
PARALLEL_JOBS="${JOBS:-8}"

# RFVP is a public, optional checkout. CI requires it for both APKs.
rfvp_dir="${AETHERKIRI_RFVP_DIR:-$PROJECT_ROOT/packages/rfvp}"
rfvp_enabled="${AETHERKIRI_ENABLE_RFVP:-}"
if [[ -z "$rfvp_enabled" ]]; then
    if [[ -f "$rfvp_dir/crates/rfvp/Cargo.toml" ]]; then
        rfvp_enabled=ON
    else
        rfvp_enabled=OFF
    fi
fi
case "$(printf '%s' "$rfvp_enabled" | tr '[:upper:]' '[:lower:]')" in
    1|on|true|yes) rfvp_enabled=ON ;;
    0|off|false|no) rfvp_enabled=OFF ;;
    *) echo "Error: Invalid AETHERKIRI_ENABLE_RFVP setting: $rfvp_enabled" >&2; exit 1 ;;
esac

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
    # directory (same normalization build_macos.sh/build_ios.sh/build_linux.sh apply).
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

# Resolve a Rust toolchain that can build for the requested Android target.
# Homebrew's Rust formula ships without Android targets, so a cargo found in
# PATH may fail with E0463 ("can't find crate for core") even though rustup
# toolchains with the target exist on the machine. CMake locates cargo via
# find_program(), so the fix is to prepend the right toolchain's bin directory
# to PATH before configure time.
ensure_android_rust() {
    local triple="$1"
    local cargo_dir
    local sysroot
    local toolchain_bin=""
    local candidate

    # An explicit CARGO override always wins; make sure CMake can see it.
    if [[ -n "${CARGO:-}" ]]; then
        cargo_dir="$(dirname "$CARGO")"
        case ":$PATH:" in
            *":$cargo_dir:"*) ;;
            *) export PATH="$cargo_dir:$PATH" ;;
        esac
        return 0
    fi

    if [[ -z "$(command -v cargo || true)" ]]; then
        echo "Error: cargo not found in PATH. Install Rust from https://rustup.rs," >&2
        echo "       then add the Android target: rustup target add $triple" >&2
        exit 1
    fi

    local rustup_home="${RUSTUP_HOME:-$HOME/.rustup}"
    sysroot="$(rustc --print sysroot 2>/dev/null || true)"
    if [[ -n "$sysroot" && -d "$sysroot/lib/rustlib/$triple" ]]; then
        local rustc_bin
        rustc_bin="$(rustup which rustc 2>/dev/null || true)"
        if [[ -n "$rustc_bin" && -x "$rustc_bin" ]]; then
            toolchain_bin="$(dirname "$rustc_bin")"
            if [[ -x "$toolchain_bin/cargo" ]]; then
                case ":$PATH:" in
                    *":$toolchain_bin:"*) ;;
                    *) export PATH="$toolchain_bin:$PATH" ;;
                esac
            fi
        fi
        return 0
    fi

    if [[ -d "$rustup_home/toolchains" ]]; then
        # Prefer a stable toolchain when several provide the target.
        for candidate in "$rustup_home"/toolchains/*/; do
            candidate="${candidate%/}"
            [[ -x "$candidate/bin/cargo" && -d "$candidate/lib/rustlib/$triple" ]] || continue
            if [[ "$(basename "$candidate")" == stable-* || -z "$toolchain_bin" ]]; then
                toolchain_bin="$candidate/bin"
            fi
        done
    fi

    if [[ -z "$toolchain_bin" ]]; then
        echo "Error: The active Rust toolchain lacks the '$triple' target and no rustup" >&2
        echo "       toolchain in $rustup_home/toolchains provides it." >&2
        echo "       Fix with: rustup target add $triple" >&2
        exit 1
    fi

    echo "[INFO] Active cargo is missing '$triple'; using rustup toolchain: $toolchain_bin"
    export PATH="$toolchain_bin:$PATH"
}

find_android_ndk() {
    local candidate
    # A caller-selected NDK must win over SDK auto-discovery. This lets the
    # native extension use the same libc++ ABI as Godot's export template.
    for candidate in "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK:-}" "${NDK_HOME:-}"; do
        [[ -z "$candidate" ]] && continue
        candidate="${candidate%.}"
        if [[ -f "$candidate/build/cmake/android.toolchain.cmake" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done

    if [[ -n "${ANDROID_NDK_VERSION:-}" ]]; then
        candidate="$ANDROID_HOME/ndk/$ANDROID_NDK_VERSION"
        if [[ -f "$candidate/build/cmake/android.toolchain.cmake" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    fi

    if [[ -d "$ANDROID_HOME/ndk" ]]; then
        # Godot 4.7 Android export templates are built with NDK r28. Prefer
        # an installed r28 release so the bundled libc++_shared.so matches
        # native extension ABI expectations.
        candidate="$(find "$ANDROID_HOME/ndk" -maxdepth 1 -mindepth 1 -type d -name '28.*' \
            -exec test -f '{}/build/cmake/android.toolchain.cmake' ';' -print \
            | sort -V | tail -1)"
        if [[ -n "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
        find "$ANDROID_HOME/ndk" -maxdepth 1 -mindepth 1 -type d \
            -exec test -f '{}/build/cmake/android.toolchain.cmake' ';' -print \
            | sort -V | tail -1
        return 0
    fi

    return 1
}

ANDROID_NDK_HOME_RESOLVED="$(find_android_ndk || true)"
if [[ -z "$ANDROID_NDK_HOME_RESOLVED" ]]; then
    echo "Error: Android NDK not found. Install one with Android Studio or sdkmanager." >&2
    exit 1
fi
export ANDROID_HOME
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_NDK_HOME="$ANDROID_NDK_HOME_RESOLVED"
export ANDROID_NDK="$ANDROID_NDK_HOME_RESOLVED"

if [[ "$CONFIGURE_ONLY" != true ]]; then
    if [[ ! -x "$GODOT_BIN" ]]; then
        echo "Error: Android APK export requires Godot at $GODOT_BIN. Set GODOT_BIN to the editor executable." >&2
        exit 1
    fi
    if [[ ! -f "$GODOT_TEMPLATE_DIR/android_debug.apk" || ! -f "$GODOT_TEMPLATE_DIR/android_release.apk" ]]; then
        echo "Error: Android APK export requires android_debug.apk and android_release.apk in $GODOT_TEMPLATE_DIR." >&2
        exit 1
    fi
    # The Android export uses a custom Gradle build template (minSdk 26 lives in
    # export_presets.cfg). The template is generated content and gitignored;
    # materialize it from the installed Godot export templates when missing.
    # Layout mirrors Godot's official installer (ExportTemplateManager::
    # install_android_template): <android>/.build_version marks the template
    # version, <android>/build/.gdignore keeps Godot from scanning it.
    if [[ ! -f "$GODOT_APP_DIR/android/.build_version" || ! -f "$GODOT_APP_DIR/android/build/build.gradle" ]]; then
        if [[ ! -f "$GODOT_TEMPLATE_DIR/android_source.zip" ]]; then
            echo "Error: Android build template missing and " >&2
            echo "       $GODOT_TEMPLATE_DIR/android_source.zip not found." >&2
            echo "       Install Godot export templates or set GODOT_TEMPLATE_DIR." >&2
            exit 1
        fi
        echo "Installing Godot Android build template into apps/godot_app/android/build"
        rm -rf "$GODOT_APP_DIR/android"
        mkdir -p "$GODOT_APP_DIR/android/build"
        unzip -qo "$GODOT_TEMPLATE_DIR/android_source.zip" -d "$GODOT_APP_DIR/android/build"
        printf '%s\n' "${GODOT_TEMPLATE_DIR##*/}" > "$GODOT_APP_DIR/android/.build_version"
        : > "$GODOT_APP_DIR/android/build/.gdignore"
    fi

    # The generated Gradle template owns Java/resources outside the Godot PCK.
    # Stage the source host on every build so template updates cannot omit it.
    python3 "$PROJECT_ROOT/tools/stage_tyrano_android.py" \
        --build-dir "$GODOT_APP_DIR/android/build"
    RENPY_BUNDLE_DIR="${AETHER_RENPY_RUNTIME_DIR:-}"
    if [[ -z "$RENPY_BUNDLE_DIR" ]]; then
        echo "==> Preparing the native Ren'Py Android runtime"
        RENPY_BUNDLE_DIR="$(python3 "$PROJECT_ROOT/tools/prepare_renpy_runtime.py" android \
            --arch arm64 --ndk "$ANDROID_NDK_HOME_RESOLVED" | tail -n 1)"
    fi
    python3 "$PROJECT_ROOT/tools/stage_renpy_android.py" \
        --build-dir "$GODOT_APP_DIR/android/build" --runtime "$RENPY_BUNDLE_DIR"
    python3 "$PROJECT_ROOT/tools/stage_mobile_window_android.py" \
        --build-dir "$GODOT_APP_DIR/android/build"
fi

command -v cmake >/dev/null
NINJA_BIN="${CMAKE_MAKE_PROGRAM:-$(command -v ninja || command -v ninja-build || true)}"
if [[ -z "$NINJA_BIN" ]]; then
    echo "Error: Ninja build tool not found. Install ninja and ensure it is available in PATH." >&2
    exit 1
fi
export CMAKE_MAKE_PROGRAM="$NINJA_BIN"

if [[ ! -d "$ANDROID_HOME" ]]; then
    echo "Error: Android SDK not found at $ANDROID_HOME." >&2
    exit 1
fi

is_elf_file() {
    local path="$1"
    [[ -f "$path" ]] || return 1
    [[ "$(dd if="$path" bs=4 count=1 2>/dev/null | LC_ALL=C od -An -tx1 | tr -d ' \n')" == "7f454c46" ]]
}

copy_android_so() {
    local src="$1"
    local dst="$2"

    rm -f "$dst"
    if command -v rsync >/dev/null; then
        rsync -a "$src" "$dst"
    else
        dd if="$src" of="$dst" bs=1048576 status=none
        chmod 755 "$dst"
    fi
    if is_elf_file "$dst"; then
        return 0
    fi

    sync
    sleep 1
    rm -f "$dst"
    if command -v rsync >/dev/null; then
        rsync -a "$src" "$dst"
    else
        dd if="$src" of="$dst" bs=1048576 status=none
        chmod 755 "$dst"
    fi
    if ! is_elf_file "$dst"; then
        echo "Error: staged Android library is not a valid ELF file: $dst" >&2
        exit 1
    fi
}

ensure_android_godot_cpp_package_config() {
    local triplet_root="$1"
    local config_dir="$triplet_root/share/unofficial-godot-cpp"
    local config_file="$config_dir/unofficial-godot-cpp-config.cmake"
    local include_dir="$triplet_root/include/godot_cpp"
    local lib_file

    if [[ -f "$config_file" ]]; then
        return
    fi

    lib_file="$(find "$triplet_root/lib" -maxdepth 1 -name 'libgodot-cpp*.a' -print -quit)"
    if [[ -z "$lib_file" || ! -d "$include_dir" ]]; then
        echo "Error: restored Android vcpkg bundle is missing godot-cpp package files." >&2
        echo "       Expected include directory: $include_dir" >&2
        echo "       Expected static library matching: $triplet_root/lib/libgodot-cpp*.a" >&2
        exit 1
    fi

    mkdir -p "$config_dir"
    cat > "$config_file" <<EOF
get_filename_component(_godot_cpp_prefix "\${CMAKE_CURRENT_LIST_DIR}/../.." ABSOLUTE)
if(NOT TARGET unofficial::godot::cpp)
    add_library(unofficial::godot::cpp STATIC IMPORTED)
    set_target_properties(unofficial::godot::cpp PROPERTIES
        IMPORTED_LOCATION "\${_godot_cpp_prefix}/lib/$(basename "$lib_file")"
        INTERFACE_INCLUDE_DIRECTORIES "\${_godot_cpp_prefix}/include"
    )
endif()
unset(_godot_cpp_prefix)
EOF
    echo "[INFO] Recreated missing godot-cpp CMake package config: $config_file"
}

build_abi() {
    local abi="$1"
    local cmake_config_preset
    local cmake_build_preset
    local cmake_build_dir
    local godot_bin_dir
    local vcpkg_triplet_dir
    local libomp_path
    local android_strip_path
    local cxx_runtime_path
    local runtime_library
    local runtime_libraries=()
    local cmake_config_args=(
        -D "CMAKE_MAKE_PROGRAM=$CMAKE_MAKE_PROGRAM"
        -D "AETHERKIRI_ENABLE_INTERNAL=${AETHERKIRI_ENABLE_INTERNAL:-ON}"
        -D "AETHERKIRI_ENABLE_WA2=${AETHERKIRI_ENABLE_WA2:-ON}"
        -D "AETHERKIRI_LEAFTTT_DIR=${AETHERKIRI_LEAFTTT_DIR:-$PROJECT_ROOT/packages/AetherLeafTtt}"
        -D "AETHERKIRI_ENABLE_FLASH=${AETHERKIRI_ENABLE_FLASH:-ON}"
        -D "AETHERKIRI_ENABLE_RFVP=$rfvp_enabled"
        -D "AETHERKIRI_RFVP_DIR=$rfvp_dir"
        -D "AETHERKIRI_ENABLE_LUCA=${AETHERKIRI_ENABLE_LUCA:-OFF}"
        -D "AETHERKIRI_ENABLE_NEXAS=${AETHERKIRI_ENABLE_NEXAS:-OFF}"
        -D "AETHERKIRI_LUCA_DIR=${AETHERKIRI_LUCA_DIR:-$PROJECT_ROOT/packages/AetherLuca}"
        -D "AETHERKIRI_NEXAS_DIR=${AETHERKIRI_NEXAS_DIR:-$PROJECT_ROOT/packages/AetherNeXAS}"
        -D "AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}"
        -D "AETHERKIRI_SOFTPAL_DIR=${AETHERKIRI_SOFTPAL_DIR:-$PROJECT_ROOT/packages/AetherSoftPal}"
    )

    case "$abi" in
        arm64-v8a)
            cmake_config_preset="Android arm64 ${BUILD_TYPE_CAP} Config"
            cmake_build_preset="Android arm64 ${BUILD_TYPE_CAP} Build"
            ensure_android_rust "aarch64-linux-android"
            ;;
        *)
            echo "Error: Android ABI '$abi' is not wired for the Godot migration yet. Use arm64-v8a." >&2
            exit 1
            ;;
    esac

    cmake_build_dir="$PROJECT_ROOT/out/android/$abi/$BUILD_TYPE_LOWER"
    godot_bin_dir="$GODOT_APP_DIR/bin/android/$abi/$BUILD_TYPE_LOWER"
    vcpkg_triplet_dir="$cmake_build_dir/vcpkg_installed/arm64-android"

    echo "==> Building Android native libraries ($abi, $BUILD_TYPE_LOWER)"
    if [[ "${SKIP_ANDROID_VCPKG_INSTALL:-}" == "1" ]]; then
        if [[ ! -d "$VCPKG_ROOT/installed/arm64-android" ]]; then
            echo "Error: SKIP_ANDROID_VCPKG_INSTALL=1 but prebuilt vcpkg triplet is missing: $VCPKG_ROOT/installed/arm64-android" >&2
            exit 1
        fi
        mkdir -p "$cmake_build_dir"
        rm -rf "$cmake_build_dir/vcpkg_installed"
        ln -s "$VCPKG_ROOT/installed" "$cmake_build_dir/vcpkg_installed"
        ensure_android_godot_cpp_package_config "$cmake_build_dir/vcpkg_installed/arm64-android"
        cmake_config_args+=(
            -D "VCPKG_MANIFEST_INSTALL=OFF"
            -D "VCPKG_INSTALLED_DIR=$cmake_build_dir/vcpkg_installed"
        )
    fi

    cmake --preset "$cmake_config_preset" --fresh "${cmake_config_args[@]}"
    # CI persists completed dependency packages before compiling the app, so
    # an unrelated compiler/export failure does not discard the warm cache.
    if [[ "$CONFIGURE_ONLY" == true ]]; then
        return 0
    fi
    cmake --build --preset "$cmake_build_preset" -- -j"$PARALLEL_JOBS"

    mkdir -p "$godot_bin_dir"
    copy_android_so "$cmake_build_dir/abi/libengine_api.so" "$godot_bin_dir/libengine_api.so"
    copy_android_so "$cmake_build_dir/bridge/godot_extension/libaether_kiri_godot.so" "$godot_bin_dir/libaether_kiri_godot.so"
    while IFS= read -r runtime_library; do
        [[ -n "$runtime_library" ]] || continue
        copy_android_so "$runtime_library" "$godot_bin_dir/$(basename "$runtime_library")"
        runtime_libraries+=("$godot_bin_dir/$(basename "$runtime_library")")
    done < "$cmake_build_dir/runtime-libraries-$BUILD_TYPE_LOWER.txt"
    copy_android_so "$vcpkg_triplet_dir/lib/libSDL2.so" "$godot_bin_dir/libSDL2.so"
    libomp_path="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/lib/clang/19/lib/linux/aarch64/libomp.so"
    if [[ ! -f "$libomp_path" ]]; then
        libomp_path="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -path '*/lib/linux/aarch64/libomp.so' -print -quit)"
    fi
    if [[ -z "$libomp_path" || ! -f "$libomp_path" ]]; then
        echo "Error: Android OpenMP runtime libomp.so not found under $ANDROID_NDK_HOME." >&2
        exit 1
    fi
    copy_android_so "$libomp_path" "$godot_bin_dir/libomp.so"

    # Only strip the packaging copies. The CMake outputs retain full symbols
    # for native crash symbolication and debugger symbol loading. Opt in to
    # shipping those symbols when an on-device native debugging session needs them.
    if [[ "$BUILD_TYPE_LOWER" == "release" || "${KEEP_ANDROID_DEBUG_SYMBOLS:-0}" != "1" ]]; then
        android_strip_path="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" \
            -path '*/bin/llvm-strip' \( -type f -o -type l \) -print -quit)"
        if [[ -z "$android_strip_path" || ! -x "$android_strip_path" ]]; then
            echo "Error: Android llvm-strip not found under $ANDROID_NDK_HOME." >&2
            exit 1
        fi
        echo "==> Removing non-runtime symbols from staged Android $BUILD_TYPE_CAP libraries (full symbols remain in $cmake_build_dir)"
        AETHERKIRI_STRIP_TOOL="$android_strip_path" \
            "$PROJECT_ROOT/tools/strip_runtime_symbols.sh" elf \
            "$godot_bin_dir/libengine_api.so" \
            "$godot_bin_dir/libaether_kiri_godot.so" \
            "$godot_bin_dir/libSDL2.so" \
            "$godot_bin_dir/libomp.so"
        for runtime_library in "${runtime_libraries[@]:-}"; do
            [[ -n "$runtime_library" ]] || continue
            AETHERKIRI_STRIP_TOOL="$android_strip_path" \
                "$PROJECT_ROOT/tools/strip_runtime_symbols.sh" elf "$runtime_library"
        done
    fi
    cxx_runtime_path="$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" \
        -path '*/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so' -print -quit)"
    python3 "$PROJECT_ROOT/tools/stage_systemnnn_android.py" \
        --build-dir "$GODOT_APP_DIR/android/build" --native-manifest "$cmake_build_dir/runtime-libraries-$BUILD_TYPE_LOWER.txt"
    python3 "$PROJECT_ROOT/tools/stage_unity_android.py" \
        --build-dir "$GODOT_APP_DIR/android/build" --cache "$PROJECT_ROOT/out/aether-unity" \
        --sdk "$ANDROID_HOME" --ndk "$ANDROID_NDK_HOME_RESOLVED" --prefix "$vcpkg_triplet_dir"
    python3 "$PROJECT_ROOT/tools/stage_android_runtime_libraries.py" \
        --build-dir "$GODOT_APP_DIR/android/build" --source-dir "$godot_bin_dir" \
        --manifest "$cmake_build_dir/runtime-libraries-$BUILD_TYPE_LOWER.txt" --abi "$abi" \
        --cxx-runtime "$cxx_runtime_path"
}

IFS=',' read -r -a ABI_LIST <<< "$ABIS"
for abi in "${ABI_LIST[@]}"; do
    build_abi "$abi"
done

if [[ "$CONFIGURE_ONLY" == true ]]; then
    echo "Android native configuration and dependencies are ready."
    exit 0
fi

echo "==> Exporting Godot Android APK"
mkdir -p "$PROJECT_ROOT/out/godot/android/$BUILD_TYPE_LOWER"
export_path="$PROJECT_ROOT/out/godot/android/$BUILD_TYPE_LOWER/Aether-$BUILD_TYPE_LOWER.apk"
export_preset="Android ${BUILD_TYPE_CAP}"
python3 "$PROJECT_ROOT/tools/stage_godot_guest.py"
AETHER_GODOT_ANDROID_NDK="$ANDROID_NDK_HOME_RESOLVED" python3 "$PROJECT_ROOT/tools/stage_godot_guest.py" --platform android --arch arm64 --mode "$BUILD_TYPE_LOWER" \
    --template-dir "$GODOT_TEMPLATE_DIR" --output "$GODOT_APP_DIR/android/build/libs/$BUILD_TYPE_LOWER/godot-lib.template_$BUILD_TYPE_LOWER.aar"
export_mode="--export-debug"
if [[ "$BUILD_TYPE_LOWER" == "release" ]]; then
    export_mode="--export-release"
fi
godot_export_command=("$GODOT_BIN")
macos_host_extension="$GODOT_APP_DIR/bin/macos/$BUILD_TYPE_LOWER/libaether_kiri_godot.dylib"
if [[ "$(uname -m)" == "arm64" && -f "$macos_host_extension" &&
      "$(lipo -archs "$macos_host_extension" 2>/dev/null || true)" == "x86_64" ]]; then
    # This private native host extension is currently x86_64-only. Match
    # the editor process to the staged host extension while
    # it imports the project; the exported Android libraries remain arm64.
    godot_export_command=(arch -x86_64 "$GODOT_BIN")
fi
# Export to a fresh directory so a zero exit without a new APK cannot pass.
export_tmp_dir="$(mktemp -d "$(dirname "$export_path")/.aether-export.XXXXXXXX")"
trap 'rm -rf -- "${export_tmp_dir:?}"' EXIT
export_tmp_path="$export_tmp_dir/$(basename "$export_path")"
"${godot_export_command[@]}" --headless --path "$GODOT_APP_DIR" \
    "$export_mode" "$export_preset" "$export_tmp_path"
python3 - "$export_tmp_path" "$export_path" "$rfvp_enabled" "${ABI_LIST[@]}" <<'PY'
import os
import sys
from zipfile import BadZipFile, ZipFile

apk, destination, rfvp_enabled, *abis = sys.argv[1:]
required = {"AndroidManifest.xml"}
for abi in abis:
    required.update(f"lib/{abi}/{name}" for name in (
        "libaether_kiri_godot.so", "libengine_api.so", "libSDL2.so", "libomp.so",
    ))
    if rfvp_enabled == "ON":
        required.add(f"lib/{abi}/libaether_rfvp_android.so")
try:
    with ZipFile(apk) as archive:
        missing = required - {entry.filename for entry in archive.infolist() if entry.file_size}
        if missing:
            sys.exit(f"Error: Android APK is missing required entries: {', '.join(sorted(missing))}")
        if rfvp_enabled == "ON":
            # Game detection alone also embeds "rfvp". Require both the
            # provider's display name and a renderer from its linked code.
            for abi in abis:
                name = f"lib/{abi}/libaether_kiri_godot.so"
                image = archive.read(name)
                if b"FVP (rfvp)\0" not in image or b"rfvp Godot GPU Bridge\0" not in image:
                    sys.exit(f"Error: Android APK is missing the RFVP runtime in {name}")
except (OSError, BadZipFile) as error:
    sys.exit(f"Error: Godot did not produce a readable Android APK: {error}")
os.replace(apk, destination)
PY

echo "Android build output: $export_path"
