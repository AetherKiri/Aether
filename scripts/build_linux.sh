#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# shellcheck source=tools/linux_env.sh
source "$PROJECT_ROOT/tools/linux_env.sh"

BUILD_TYPE="${1:-debug}"
BUILD_TYPE_LOWER="$(echo "$BUILD_TYPE" | tr '[:upper:]' '[:lower:]')"
BUILD_TYPE_CAP="$(tr '[:lower:]' '[:upper:]' <<< "${BUILD_TYPE_LOWER:0:1}")${BUILD_TYPE_LOWER:1}"
if [[ "$BUILD_TYPE_LOWER" != "debug" && "$BUILD_TYPE_LOWER" != "release" ]]; then
    echo "Error: invalid build type '$BUILD_TYPE'. Use 'debug' or 'release'." >&2
    exit 1
fi

GODOT_APP_DIR="$PROJECT_ROOT/apps/godot_app"
GODOT_TEMPLATE_VERSION="${GODOT_TEMPLATE_VERSION:-4.7.2.stable}"
GODOT_EXPORT_TEMPLATE="${GODOT_EXPORT_TEMPLATE:-$GODOT_TEMPLATE_DIR/$GODOT_TEMPLATE_VERSION/linux_${BUILD_TYPE_LOWER}.${AETHERKIRI_LINUX_ARCH}}"
CMAKE_CONFIG_PRESET="Linux ${BUILD_TYPE_CAP} Config"
CMAKE_BUILD_PRESET="Linux ${BUILD_TYPE_CAP} Build"
CMAKE_BUILD_DIR="$PROJECT_ROOT/out/linux/$BUILD_TYPE_LOWER"
# Both Linux triplets build release-only dependencies, regardless of the app configuration.
VCPKG_RUNTIME_DIR="$PROJECT_ROOT/out/linux/vcpkg_installed/$AETHERKIRI_LINUX_TRIPLET/lib"
GODOT_BIN_DIR="$GODOT_APP_DIR/bin/linux/$BUILD_TYPE_LOWER"
GODOT_EXPORT_PRESET="Linux ${BUILD_TYPE_CAP}"
if [[ "$AETHERKIRI_LINUX_ARCH" == "arm64" ]]; then
    CMAKE_CONFIG_PRESET="Linux arm64 ${BUILD_TYPE_CAP} Config"
    CMAKE_BUILD_PRESET="Linux arm64 ${BUILD_TYPE_CAP} Build"
    GODOT_EXPORT_PRESET="Linux arm64 ${BUILD_TYPE_CAP}"
fi
GODOT_EXPORT_MODE="--export-debug"
PARALLEL_JOBS="${JOBS:-8}"
if [[ "$BUILD_TYPE_LOWER" == "release" ]]; then
    GODOT_EXPORT_MODE="--export-release"
fi

ensure_vcpkg() {
    if [[ ! -f "$VCPKG_ROOT/.vcpkg-root" ]]; then
        echo "vcpkg is missing. Run tools/setup_linux.sh first." >&2
        exit 1
    fi
    if [[ ! -x "$VCPKG_ROOT/vcpkg" ]]; then
        (cd "$VCPKG_ROOT" && ./bootstrap-vcpkg.sh -disableMetrics)
    fi
}

ensure_host_rust() {
    # Cargo resolves rustc by bare command name from PATH at build time, so a
    # distro rust shadowing the rustup proxies links Minori against a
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

ensure_godot_project_cache() {
    local project_metadata_dir="$GODOT_APP_DIR/.godot"
    local cache_metadata_dir="$AETHERKIRI_CACHE_DIR/godot-project"

    if [[ -L "$project_metadata_dir" ]]; then
        mkdir -p "$cache_metadata_dir"
        return
    fi
    if [[ -e "$project_metadata_dir" && ! -L "$project_metadata_dir" ]]; then
        echo "Using existing Godot project metadata at $project_metadata_dir"
        return
    fi
    mkdir -p "$cache_metadata_dir"
    ln -s "$cache_metadata_dir" "$project_metadata_dir"
}

ensure_godot_project_cache
command -v cmake >/dev/null
command -v patchelf >/dev/null || {
    echo "Error: patchelf is required to bundle Linux runtime libraries." >&2
    exit 1
}
NINJA_BIN="${CMAKE_MAKE_PROGRAM:-$(command -v ninja || command -v ninja-build || true)}"
if [[ -z "$NINJA_BIN" ]]; then
    echo "Error: Ninja is required for the Linux build." >&2
    exit 1
fi
export CMAKE_MAKE_PROGRAM="$NINJA_BIN"

stage_vcpkg_runtime_libraries() {
    local source_library="$1"
    local runtime_dir="$VCPKG_RUNTIME_DIR"
    local resolved_library

    if [[ ! -d "$runtime_dir" ]]; then
        echo "Error: vcpkg runtime library directory is missing: $runtime_dir" >&2
        exit 1
    fi

    while IFS= read -r resolved_library; do
        [[ -n "$resolved_library" ]] || continue
        cp -Lf "$resolved_library" "$GODOT_BIN_DIR/"
    done < <(
        LD_LIBRARY_PATH="$runtime_dir${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
            ldd "$source_library" | awk -v runtime_dir="$runtime_dir/" '
                $2 == "=>" && index($3, runtime_dir) == 1 { print $3 }
            ' | sort -u
    )
}

stage_all_vcpkg_runtime_libraries() {
    local previous_count=-1
    local current_count
    local library

    # Include the embedded engine before discovering its dependencies.
    for library in libimpacto_host.so; do
        if [[ -f "$CMAKE_BUILD_DIR/aethermages-impacto/$library" ]]; then
            cp -Lf "$CMAKE_BUILD_DIR/aethermages-impacto/$library" "$GODOT_BIN_DIR/"
        fi
    done

    while true; do
        current_count="$(find "$GODOT_BIN_DIR" -maxdepth 1 -type f -name 'lib*.so*' | wc -l)"
        if [[ "$current_count" == "$previous_count" ]]; then
            break
        fi
        previous_count="$current_count"
        while IFS= read -r -d '' library; do
            stage_vcpkg_runtime_libraries "$library"
        done < <(find "$GODOT_BIN_DIR" -maxdepth 1 -type f -name 'lib*.so*' -print0)
    done
}

stage_n2system_runtime_libraries() {
    local runtime_dir="$VCPKG_RUNTIME_DIR"
    local destination="$GODOT_BIN_DIR/n2system-runtime"
    local previous_count=-1 current_count library dependency
    while true; do
        current_count="$(find "$destination" -maxdepth 1 -type f -name '*.so*' | wc -l)"
        [[ "$current_count" != "$previous_count" ]] || break
        previous_count="$current_count"
        while IFS= read -r -d '' library; do
            while IFS= read -r dependency; do
                [[ -n "$dependency" ]] || continue
                cp -Lf "$dependency" "$destination/"
            done < <(
                LD_LIBRARY_PATH="$runtime_dir:$destination${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
                    ldd "$library" | awk -v runtime_dir="$runtime_dir/" '
                        $2 == "=>" && index($3, runtime_dir) == 1 { print $3 }
                    ' | sort -u
            )
        done < <(find "$destination" -maxdepth 1 -type f -name '*.so*' -print0)
    done
}

relocate_linux_libraries() {
    local library
    # RUNPATH applies only to a library's direct dependencies. Each bundled
    # dependency needs its own relative search path for the entire chain.
    while IFS= read -r -d '' library; do
        patchelf --set-rpath '$ORIGIN' "$library"
    done < <(find "$1" -maxdepth 1 -type f -name 'lib*.so*' -print0)
}

verify_linux_libraries() {
    local library
    local missing=0

    while IFS= read -r -d '' library; do
        if ldd "$library" | grep -q 'not found'; then
            ldd "$library" >&2
            missing=1
        fi
    done < <(find "$1" -maxdepth 1 -type f -name '*.so*' -print0)

    if ((missing)); then
        echo "Error: Linux runtime bundle has unresolved shared-library dependencies." >&2
        exit 1
    fi
}

strip_linux_runtime_libraries() {
    local binaries=()
    local binary

    while IFS= read -r -d '' binary; do
        binaries+=("$binary")
    # The official Godot executable is already stripped; only our runtime
    # libraries need their non-runtime symbols removed.
    done < <(find "$@" -maxdepth 1 -type f \
        \( -name '*.so' -o -name '*.so.*' \) \
        -print0)
    if ((${#binaries[@]})); then
        "$PROJECT_ROOT/tools/strip_runtime_symbols.sh" elf "${binaries[@]}"
    fi
}

stage_export_runtime_libraries() {
    find "$GODOT_BIN_DIR" -maxdepth 1 -type f -name 'lib*.so*' \
        -exec cp -Lf {} "$GODOT_EXPORT_DIR/" \;
    rm -rf "$GODOT_EXPORT_DIR/n2system-runtime"
    if [[ -d "$GODOT_BIN_DIR/n2system-runtime" ]]; then
        cp -R "$GODOT_BIN_DIR/n2system-runtime" "$GODOT_EXPORT_DIR/"
    fi
}

stage_release_extension_for_editor_scan() {
    if [[ "$BUILD_TYPE_LOWER" != "release" ]]; then
        return
    fi

    # Godot opens the host debug GDExtension while importing the project,
    # including before a release export. Use the ABI-compatible release
    # runtime for that scan when this job has not built debug yet.
    local debug_dir="$GODOT_APP_DIR/bin/linux/debug"
    mkdir -p "$debug_dir"
    find "$GODOT_BIN_DIR" -maxdepth 1 -type f -name 'lib*.so*' \
        -exec cp -Lf {} "$debug_dir/" \;
    rm -rf "$debug_dir/n2system-runtime"
    if [[ -d "$GODOT_BIN_DIR/n2system-runtime" ]]; then
        cp -R "$GODOT_BIN_DIR/n2system-runtime" "$debug_dir/"
    fi
}

echo "==> Building Linux engine and Godot extension"
cmake --preset "$CMAKE_CONFIG_PRESET" \
    -D "CMAKE_MAKE_PROGRAM=$CMAKE_MAKE_PROGRAM" \
    -D "AETHERKIRI_ENABLE_INTERNAL=${AETHERKIRI_ENABLE_INTERNAL:-ON}" \
    -D "AETHERKIRI_ENABLE_WA2=${AETHERKIRI_ENABLE_WA2:-ON}" \
    -D "AETHERKIRI_LEAFTTT_DIR=${AETHERKIRI_LEAFTTT_DIR:-$PROJECT_ROOT/packages/AetherLeafTtt}" \
    -D "AETHERKIRI_ENABLE_FLASH=${AETHERKIRI_ENABLE_FLASH:-ON}" \
    -D "AETHERKIRI_ENABLE_N2SYSTEM=${AETHERKIRI_ENABLE_N2SYSTEM:-ON}" \
    -D "AETHERKIRI_N2SYSTEM_DIR=${AETHERKIRI_N2SYSTEM_DIR:-$PROJECT_ROOT/packages/AetherN2System}" \
    -D "AETHERKIRI_ENABLE_LUCA=${AETHERKIRI_ENABLE_LUCA:-OFF}" \
    -D "AETHERKIRI_ENABLE_NEXAS=${AETHERKIRI_ENABLE_NEXAS:-OFF}" \
    -D "AETHERKIRI_LUCA_DIR=${AETHERKIRI_LUCA_DIR:-$PROJECT_ROOT/packages/AetherLuca}" \
    -D "AETHERKIRI_NEXAS_DIR=${AETHERKIRI_NEXAS_DIR:-$PROJECT_ROOT/packages/AetherNeXAS}" \
    -D "AETHERKIRI_ENABLE_SOFTPAL_RUNTIME=${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}" \
    -D "AETHERKIRI_SOFTPAL_DIR=${AETHERKIRI_SOFTPAL_DIR:-$PROJECT_ROOT/packages/AetherSoftPal}"
cmake --build --preset "$CMAKE_BUILD_PRESET" -- -j"$PARALLEL_JOBS"

mkdir -p "$GODOT_BIN_DIR"
cp -f "$CMAKE_BUILD_DIR/abi/libengine_api.so" "$GODOT_BIN_DIR/"
cp -f "$CMAKE_BUILD_DIR/bridge/godot_extension/libaether_kiri_godot.so" "$GODOT_BIN_DIR/"
python3 "$PROJECT_ROOT/tools/stage_n2system_runtime.py" \
    --manifest "$CMAKE_BUILD_DIR/n2system-runtime-publish.txt" \
    --destination "$GODOT_BIN_DIR/n2system-runtime"
if [[ -d "$GODOT_BIN_DIR/n2system-runtime" ]]; then
    stage_n2system_runtime_libraries
    relocate_linux_libraries "$GODOT_BIN_DIR/n2system-runtime"
    verify_linux_libraries "$GODOT_BIN_DIR/n2system-runtime"
fi
stage_all_vcpkg_runtime_libraries
relocate_linux_libraries "$GODOT_BIN_DIR"
if [[ "$BUILD_TYPE_LOWER" == "release" ]]; then
    echo "==> Removing non-runtime symbols from staged Linux Release libraries"
    strip_linux_runtime_libraries "$GODOT_BIN_DIR"
    if [[ -d "$GODOT_BIN_DIR/n2system-runtime" ]]; then
        strip_linux_runtime_libraries "$GODOT_BIN_DIR/n2system-runtime"
    fi
fi

if readelf -d "$GODOT_BIN_DIR/libengine_api.so" | grep -Fq "$CMAKE_BUILD_DIR"; then
    echo "Error: engine API retains a build-directory runtime path." >&2
    exit 1
fi
verify_linux_libraries "$GODOT_BIN_DIR"
stage_release_extension_for_editor_scan

if [[ ! -x "$GODOT_BIN" ]]; then
    echo "Error: Godot not found at $GODOT_BIN. Run tools/setup_linux.sh first." >&2
    exit 1
fi
if [[ ! -f "$GODOT_EXPORT_TEMPLATE" ]]; then
    echo "Error: Linux export template not found at $GODOT_EXPORT_TEMPLATE. Run tools/setup_linux.sh first." >&2
    exit 1
fi

python3 "$PROJECT_ROOT/tools/stage_godot_guest.py"
echo "==> Validating GDExtension in headless Godot"
# Wait for background font/resource imports before shutting down the editor.
# --editor --quit can tear down the scene tree while import workers still use it.
LD_LIBRARY_PATH="$GODOT_BIN_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    "$GODOT_BIN" --headless --path "$GODOT_APP_DIR" --import \
    2>&1 | tee "$CMAKE_BUILD_DIR/godot-editor.log"
if grep -E 'SCRIPT ERROR:|^ERROR:' "$CMAKE_BUILD_DIR/godot-editor.log"; then
    echo "Error: Godot editor could not load the staged Linux runtime." >&2
    exit 1
fi

GODOT_EXPORT_DIR="$PROJECT_ROOT/out/godot/linux/$BUILD_TYPE_LOWER"
GODOT_EXPORT_APP="$GODOT_EXPORT_DIR/AetherKiri.$AETHERKIRI_LINUX_ARCH"
mkdir -p "$GODOT_EXPORT_DIR"
echo "==> Exporting Linux Godot application"
LD_LIBRARY_PATH="$GODOT_BIN_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" \
    "$GODOT_BIN" --headless --path "$GODOT_APP_DIR" \
    "$GODOT_EXPORT_MODE" "$GODOT_EXPORT_PRESET" "$GODOT_EXPORT_APP"

# Godot loads Fontconfig before the extension. Use the bundled version at
# that first load as well, so Pango cannot bind to an older system copy with
# the same SONAME. Keep the PCK external so relocating ELF sections cannot
# damage embedded resources.
test -f "$GODOT_EXPORT_DIR/AetherKiri.pck"
python3 "$PROJECT_ROOT/tools/stage_godot_guest.py" --platform linuxbsd --arch "$AETHERKIRI_LINUX_ARCH" --mode "$BUILD_TYPE_LOWER" --output "$GODOT_EXPORT_APP"
patchelf --set-rpath '$ORIGIN' "$GODOT_EXPORT_APP"
stage_export_runtime_libraries
if [[ "$BUILD_TYPE_LOWER" == "release" ]]; then
    echo "==> Removing non-runtime symbols from exported Linux Release libraries"
    strip_linux_runtime_libraries "$GODOT_EXPORT_DIR"
fi
verify_linux_libraries "$GODOT_EXPORT_DIR"
RENPY_BUNDLE_DIR="${AETHER_RENPY_RUNTIME_DIR:-}"
if [[ -z "$RENPY_BUNDLE_DIR" ]]; then
    echo "==> Preparing the native Ren'Py runtime"
    RENPY_BUNDLE_DIR="$(python3 "$PROJECT_ROOT/tools/prepare_renpy_runtime.py" linux --arch "$AETHERKIRI_LINUX_ARCH" | tail -n 1)"
fi
python3 "$PROJECT_ROOT/tools/stage_renpy_bundle.py" linux \
    --runtime "$RENPY_BUNDLE_DIR" --destination "$GODOT_EXPORT_DIR"
if [[ -f "$PROJECT_ROOT/packages/AetherUnity/runtime/CMakeLists.txt" ]]; then
    python3 "$PROJECT_ROOT/tools/stage_unity_linux.py" --destination "$GODOT_EXPORT_DIR" \
        --prefix "${VCPKG_RUNTIME_DIR%/lib}"
fi
echo "Linux build output: $GODOT_EXPORT_APP"
