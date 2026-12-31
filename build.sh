#!/usr/bin/env bash
#
# build.sh — krkr2 unified build entry point
#
# Usage:
#   ./build.sh <platform> [options]
#   ./build.sh                          # Interactive platform selection
#
# Platforms:
#   android, ios, macos, linux, web
#
# Options:
#   debug|release       Build type (default: debug)
#   --abi=<abis>        Android only: target ABIs (default: arm64-v8a)
#   --configure-only    Android only: prepare native dependencies without building
#   --simulator         iOS only: build for iOS Simulator
#   --package-ipa       iOS only: build unsigned .ipa package for sideloading
#   --jobs=<N>          Parallel build jobs (default: 8)
#   --clean             Clean build artifacts before building
#   --help, -h          Show this help message
#
# Examples:
#   ./build.sh android debug --abi=arm64-v8a
#   ./build.sh ios release
#   ./build.sh macos debug --jobs=16
#   ./build.sh web release
#   ./build.sh --clean android release
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_SCRIPTS_DIR="$SCRIPT_DIR/scripts"

# Keep the private package opt-in at the build boundary. CI sets
# AETHERKIRI_WITH_INTERNAL; local builds auto-detect the checked-out package.
internal_setting="${AETHERKIRI_ENABLE_INTERNAL:-}"
if [[ -z "$internal_setting" && -n "${AETHERKIRI_WITH_INTERNAL:-}" ]]; then
    internal_setting="$AETHERKIRI_WITH_INTERNAL"
fi
if [[ -z "$internal_setting" ]]; then
    internal_package_dir="${AETHERKIRI_INTERNAL_DIR:-$SCRIPT_DIR/packages/AetherInternal}"
    if [[ -f "$internal_package_dir/cmake/AetherInternalConfig.cmake" ]]; then
        internal_setting="ON"
    else
        internal_setting="OFF"
    fi
fi
case "$(printf '%s' "$internal_setting" | tr '[:upper:]' '[:lower:]')" in
    1|on|true|yes) AETHERKIRI_ENABLE_INTERNAL="ON" ;;
    0|off|false|no) AETHERKIRI_ENABLE_INTERNAL="OFF" ;;
    *)
        echo "[ERROR] AETHERKIRI_ENABLE_INTERNAL must be ON/OFF or true/false, got: $internal_setting" >&2
        exit 1
        ;;
esac
export AETHERKIRI_ENABLE_INTERNAL

# SoftPal follows the same private-submodule build boundary as AetherInternal.
# Trusted CI enables it explicitly; local builds enable a checked-out package.
softpal_setting="${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-}"
if [[ -z "$softpal_setting" && -n "${AETHERKIRI_WITH_INTERNAL:-}" ]]; then
    softpal_setting="$AETHERKIRI_WITH_INTERNAL"
fi
if [[ -z "$softpal_setting" ]]; then
    softpal_package_dir="${AETHERKIRI_SOFTPAL_DIR:-$SCRIPT_DIR/packages/AetherSoftPal}"
    if [[ -f "$softpal_package_dir/cmake/AetherSoftPalConfig.cmake" ]]; then
        softpal_setting="ON"
    else
        softpal_setting="OFF"
    fi
fi
case "$(printf '%s' "$softpal_setting" | tr '[:upper:]' '[:lower:]')" in
    1|on|true|yes) AETHERKIRI_ENABLE_SOFTPAL_RUNTIME="ON" ;;
    0|off|false|no) AETHERKIRI_ENABLE_SOFTPAL_RUNTIME="OFF" ;;
    *)
        echo "[ERROR] AETHERKIRI_ENABLE_SOFTPAL_RUNTIME must be ON/OFF or true/false, got: $softpal_setting" >&2
        exit 1
        ;;
esac
export AETHERKIRI_ENABLE_SOFTPAL_RUNTIME
# CI passes the trust decision explicitly. Developers can use a pinned
# submodule or an external checkout and can opt out of either.
if [[ -z "${AETHERKIRI_ENABLE_NEXAS:-}" ]]; then
    if [[ -n "${AETHERKIRI_WITH_INTERNAL:-}" ]]; then
        AETHERKIRI_ENABLE_NEXAS="$AETHERKIRI_WITH_INTERNAL"
    elif [[ -f "${AETHERKIRI_NEXAS_DIR:-$SCRIPT_DIR/packages/AetherNeXAS}/cmake/AetherNeXASConfig.cmake" ]]; then
        AETHERKIRI_ENABLE_NEXAS=ON
    else
        AETHERKIRI_ENABLE_NEXAS=OFF
    fi
fi
case "$(printf '%s' "$AETHERKIRI_ENABLE_NEXAS" | tr '[:upper:]' '[:lower:]')" in
    1|on|true|yes) export AETHERKIRI_ENABLE_NEXAS=ON ;;
    0|off|false|no) export AETHERKIRI_ENABLE_NEXAS=OFF ;;
    *) echo "[ERROR] Invalid AETHERKIRI_ENABLE_NEXAS" >&2; exit 1 ;;
esac

# Luca is optional even in trusted builds. Public CI must ignore cached checkouts.
if [[ -z "${AETHERKIRI_ENABLE_LUCA:-}" ]]; then
    AETHERKIRI_ENABLE_LUCA=OFF
    case "$(printf '%s' "${AETHERKIRI_WITH_INTERNAL:-true}" | tr '[:upper:]' '[:lower:]')" in
        1|on|true|yes)
            if [[ -f "${AETHERKIRI_LUCA_DIR:-$SCRIPT_DIR/packages/AetherLuca}/CMakeLists.txt" ]]; then
                AETHERKIRI_ENABLE_LUCA=ON
            fi ;;
    esac
fi
case "$(printf '%s' "$AETHERKIRI_ENABLE_LUCA" | tr '[:upper:]' '[:lower:]')" in
    1|on|true|yes) export AETHERKIRI_ENABLE_LUCA=ON ;;
    0|off|false|no) export AETHERKIRI_ENABLE_LUCA=OFF ;;
    *) echo "[ERROR] Invalid AETHERKIRI_ENABLE_LUCA" >&2; exit 1 ;;
esac

# WA2 also needs a private provider, which public CI does not check out.
# Preserve explicit overrides and detect the provider for local builds.
wa2_setting="${AETHERKIRI_ENABLE_WA2:-}"
if [[ -z "$wa2_setting" && -n "${AETHERKIRI_WITH_INTERNAL:-}" ]]; then
    wa2_setting="$AETHERKIRI_WITH_INTERNAL"
fi
if [[ -z "$wa2_setting" ]]; then
    leafttt_package_dir="${AETHERKIRI_LEAFTTT_DIR:-$SCRIPT_DIR/packages/AetherLeafTtt}"
    if [[ -f "$leafttt_package_dir/cmake/AetherLeafTttConfig.cmake" ]]; then
        wa2_setting="ON"
    else
        wa2_setting="OFF"
    fi
fi
case "$(printf '%s' "$wa2_setting" | tr '[:upper:]' '[:lower:]')" in
    1|on|true|yes) AETHERKIRI_ENABLE_WA2="ON" ;;
    0|off|false|no) AETHERKIRI_ENABLE_WA2="OFF" ;;
    *)
        echo "[ERROR] AETHERKIRI_ENABLE_WA2 must be ON/OFF or true/false, got: $wa2_setting" >&2
        exit 1
        ;;
esac
export AETHERKIRI_ENABLE_WA2

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
NC='\033[0m'

# ============================================================
# Help
# ============================================================
show_help() {
    echo ""
    echo -e "${CYAN}krkr2 Unified Build Script${NC}"
    echo ""
    echo "Usage:"
    echo "  ./build.sh <platform> [options]"
    echo "  ./build.sh                          # Interactive platform selection"
    echo ""
    echo "Platforms:"
    echo "  android    Build Android Godot APK"
    echo "  ios        Build iOS Godot app/export project"
    echo "  macos      Build macOS Godot app"
    echo "  linux      Build Linux Godot app"
    echo "  web        Build Godot Web export with GDExtension side module"
    echo ""
    echo "Options:"
    echo "  debug|release       Build type (default: debug)
  --abi=<abis>        Android only: comma-separated ABIs
                      (arm64-v8a, armeabi-v7a, x86_64, x86)
  --configure-only    Android only: prepare native dependencies without building
  --simulator         iOS only: build for iOS Simulator
  --package-ipa       iOS only: build unsigned .ipa package for sideloading
  --jobs=<N>          Parallel build jobs (default: 8)
  --clean             Clean build artifacts before building
  --help, -h          Show this help message"
    echo ""
    echo "Examples:"
    echo "  ./build.sh android debug --abi=arm64-v8a"
    echo "  ./build.sh ios release"
    echo "  ./build.sh macos debug --jobs=16"
    echo "  ./build.sh web release"
    echo "  ./build.sh --clean android release"
    echo ""
}

# ============================================================
# Parse arguments
# ============================================================
PLATFORM=""
BUILD_TYPE=""
CLEAN=false
EXTRA_ARGS=()

for arg in "$@"; do
    case "$arg" in
        --help|-h)
            show_help
            exit 0
            ;;
        --clean)
            CLEAN=true
            ;;
        --jobs=*)
            export JOBS="${arg#*=}"
            ;;
        android|ios|macos|linux|web)
            PLATFORM="$arg"
            ;;
        debug|release|Debug|Release)
            BUILD_TYPE="$(echo "$arg" | tr '[:upper:]' '[:lower:]')"
            ;;
        --abi=*|--configure-only)
            EXTRA_ARGS+=("$arg")
            ;;
        --simulator)
            EXTRA_ARGS+=("$arg")
            ;;
        --simulator-arch=*)
            EXTRA_ARGS+=("$arg")
            ;;
        --package-ipa|--unsigned-ipa|--ipa)
            EXTRA_ARGS+=("$arg")
            ;;
        *)
            echo -e "${YELLOW}[WARN]${NC} Unknown argument: $arg (passing through)"
            EXTRA_ARGS+=("$arg")
            ;;
    esac
done

# ============================================================
# Interactive platform selection (if not specified)
# ============================================================
if [[ -z "$PLATFORM" ]]; then
    echo ""
    echo -e "${CYAN}==============================${NC}"
    echo -e "${CYAN}  krkr2 Build System${NC}"
    echo -e "${CYAN}==============================${NC}"
    echo ""
    echo "Select target platform:"
    echo ""
    echo "  1) android"
    echo "  2) ios"
    echo "  3) macos"
    echo "  4) linux"
    echo "  5) web"
    echo ""
    read -rp "Enter choice [1-5]: " choice
    case "$choice" in
        1|android)  PLATFORM="android" ;;
        2|ios)      PLATFORM="ios" ;;
        3|macos)    PLATFORM="macos" ;;
        4|linux)    PLATFORM="linux" ;;
        5|web)      PLATFORM="web" ;;
        *)
            echo -e "${RED}[ERROR]${NC} Invalid choice: $choice"
            exit 1
            ;;
    esac
    echo ""

    # Interactive build type selection after choosing platform
    if [[ -z "$BUILD_TYPE" ]]; then
        echo "Select build type:"
        echo ""
        echo "  1) debug (default)"
        echo "  2) release"
        echo ""
        read -rp "Enter choice [1-2] (default: 1): " bt_choice
        case "$bt_choice" in
            ""|1|debug|Debug)   BUILD_TYPE="debug" ;;
            2|release|Release)  BUILD_TYPE="release" ;;
            *)
                echo -e "${RED}[ERROR]${NC} Invalid choice: $bt_choice"
                exit 1
                ;;
        esac
        echo ""
    fi
fi

# Default build type
if [[ -z "$BUILD_TYPE" ]]; then
    BUILD_TYPE="debug"
fi

# ============================================================
# Validate platform script exists
# ============================================================
PLATFORM_SCRIPT="$BUILD_SCRIPTS_DIR/build_${PLATFORM}.sh"

if [[ ! -f "$PLATFORM_SCRIPT" ]]; then
    echo -e "${RED}[ERROR]${NC} Build script not found: $PLATFORM_SCRIPT"
    exit 1
fi

# ============================================================
# Clean (optional)
# ============================================================
if [[ "$CLEAN" == true ]]; then
    echo -e "${CYAN}Cleaning build artifacts for $PLATFORM...${NC}"
    case "$PLATFORM" in
        android)
            rm -rf "$SCRIPT_DIR/out/android"
            rm -rf "$SCRIPT_DIR/out/godot/android/$BUILD_TYPE"
            echo -e "${GREEN}[INFO]${NC} Android build artifacts cleaned."
            ;;
        ios)
            rm -rf "$SCRIPT_DIR/out/ios/$BUILD_TYPE"
            rm -rf "$SCRIPT_DIR/out/godot/ios/$BUILD_TYPE"
            echo -e "${GREEN}[INFO]${NC} iOS build artifacts cleaned."
            ;;
        macos)
            rm -rf "$SCRIPT_DIR/out/macos/$BUILD_TYPE"
            rm -rf "$SCRIPT_DIR/out/godot/macos/$BUILD_TYPE"
            echo -e "${GREEN}[INFO]${NC} macOS build artifacts cleaned."
            ;;
        linux)
            rm -rf "$SCRIPT_DIR/out/linux/$BUILD_TYPE"
            rm -rf "$SCRIPT_DIR/out/godot/linux/$BUILD_TYPE"
            echo -e "${GREEN}[INFO]${NC} Linux build artifacts cleaned."
            ;;
        web)
            rm -rf "$SCRIPT_DIR/out/web/$BUILD_TYPE"
            rm -rf "$SCRIPT_DIR/out/godot/web/$BUILD_TYPE"
            echo -e "${GREEN}[INFO]${NC} Web build artifacts cleaned."
            ;;
    esac
    echo ""
fi

# ============================================================
# Run platform build script
# ============================================================
echo -e "${CYAN}==============================${NC}"
echo -e "${CYAN}  Building: $PLATFORM ($BUILD_TYPE)${NC}"
echo -e "${CYAN}==============================${NC}"
echo ""

if [[ -f "$SCRIPT_DIR/apps/godot_app/project.godot" ]]; then
    bash "$BUILD_SCRIPTS_DIR/stage_build_commit.sh"
fi

# Ensure the script is executable
chmod +x "$PLATFORM_SCRIPT"

# Execute the platform-specific build script with arguments
exec bash "$PLATFORM_SCRIPT" "$BUILD_TYPE" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
