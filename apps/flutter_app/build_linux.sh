#!/usr/bin/env bash
set -euo pipefail

if [[ "$(uname -s)" != Linux || "$(uname -m)" != x86_64 ]]; then
  printf '%s\n' 'This Flutter build requires an x86_64 Linux host.' >&2
  exit 1
fi

app="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$app/../.." && pwd)"
mode=release
configuration=Release
native_only=false
for option in "$@"; do
  case "$option" in
    --debug) mode=debug; configuration=Debug ;;
    --release) mode=release; configuration=Release ;;
    --native-only) native_only=true ;;
    *) printf 'Usage: %s [--debug|--release] [--native-only]\n' "$0" >&2; exit 2 ;;
  esac
done

native="$root/out/flutter-native/linux/x64/$configuration"
kirikiri=${AETHERKIRI_ENABLE_KRKR2:-OFF}
wa2=${AETHERKIRI_ENABLE_WA2:-OFF}
minori=${AETHERKIRI_ENABLE_MINORI:-OFF}
bgi=${AETHERKIRI_ENABLE_BGI:-OFF}
systemnnn=${AETHERKIRI_ENABLE_SYSTEMNNN:-OFF}
flash=${AETHERKIRI_ENABLE_FLASH:-OFF}
targets=(aether_native_host)
cmake_args=()
cmake_env=()
case "${kirikiri^^}" in
  ''|0|FALSE|OFF|NO|N|IGNORE|NOTFOUND|*-NOTFOUND) kirikiri=OFF ;;
  *)
    kirikiri=ON
    native="$native-kirikiri"
    if [[ ! -f "$root/packages/AetherKrkr/CMakeLists.txt" ||
          ! -f "$root/packages/psdfile/external/psdparse/CMakeLists.txt" ]]; then
      printf '%s\n' 'Initialize the pinned packages/AetherKrkr and packages/psdfile recursively for Linux KiriKiri.' >&2
      exit 1
    fi
    vcpkg_root="${VCPKG_ROOT:-${AETHERKIRI_CACHE_DIR:-$root/.aetherkiri-cache}/vcpkg}"
    if [[ ! -x "$vcpkg_root/vcpkg" ]]; then
      printf '%s\n' 'Set VCPKG_ROOT to a bootstrapped vcpkg checkout for Linux KiriKiri.' >&2
      exit 1
    fi
    if ! command -v patchelf >/dev/null; then
      printf '%s\n' 'Linux KiriKiri requires patchelf to make the bundled libraries relocatable.' >&2
      exit 1
    fi
    vcpkg_root="$(cd "$vcpkg_root" && pwd -P)"
    vcpkg_install="$native/vcpkg_installed"
    manifest_install=ON
    if [[ -n "${AETHER_LINUX_KIRIKIRI_VCPKG_INSTALLED:-}" ]]; then
      vcpkg_install="$(cd "$AETHER_LINUX_KIRIKIRI_VCPKG_INSTALLED" && pwd -P)"
      if [[ ! -d "$vcpkg_install/x64-linux/lib" ]]; then
        printf '%s\n' 'AETHER_LINUX_KIRIKIRI_VCPKG_INSTALLED must contain an x64-linux vcpkg prefix.' >&2
        exit 1
      fi
      manifest_install=OFF
    fi
    prefix="$vcpkg_install/x64-linux"
    cmake_env+=("PKG_CONFIG_PATH=$prefix/lib/pkgconfig:$prefix/share/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}")
    cmake_args+=(
      "-DCMAKE_TOOLCHAIN_FILE=$vcpkg_root/scripts/buildsystems/vcpkg.cmake"
      "-DVCPKG_MANIFEST_DIR=$app/native/linux"
      "-DVCPKG_INSTALLED_DIR=$vcpkg_install"
      "-DVCPKG_MANIFEST_INSTALL=$manifest_install"
      "-DVCPKG_OVERLAY_PORTS=$root/vcpkg/ports"
      "-DVCPKG_OVERLAY_TRIPLETS=$root/vcpkg/triplets"
      -DVCPKG_TARGET_TRIPLET=x64-linux
      -DBUILD_GPU_BRIDGE=OFF
    )
    ;;
esac
case "${flash^^}" in
  ''|0|FALSE|OFF|NO|N|IGNORE|NOTFOUND|*-NOTFOUND) flash=OFF ;;
  *) flash=ON; targets+=(aether_flash_session) ;;
esac
softpal=${AETHERKIRI_ENABLE_SOFTPAL_RUNTIME:-OFF}
renpy=OFF
renpy_sdk=
if [[ -n "${AETHER_RENPY_SDK:-}" ]]; then
  renpy_sdk="$(cd "$AETHER_RENPY_SDK" && pwd -P)"
  if [[ ! -r "$renpy_sdk/renpy.py" ||
        ! -r "$renpy_sdk/lib/py3-linux-x86_64/librenpython.so" ||
        ! -r "$renpy_sdk/lib/python3.12/site-packages/greenlet/__init__.py" ]]; then
    printf '%s\n' 'AETHER_RENPY_SDK must point to a prepared Linux x86_64 Ren’Py 8.5.3 SDK.' >&2
    exit 1
  fi
  renpy=ON
fi
provider_media=OFF
for enabled in "$wa2" "$minori" "$bgi"; do
  case "${enabled^^}" in
    0|FALSE|OFF|NO|N|IGNORE|NOTFOUND|*-NOTFOUND) ;;
    *) provider_media=ON; break ;;
  esac
done
movies=$systemnnn
for enabled in "$provider_media" "$softpal"; do
  case "${enabled^^}" in
    0|FALSE|OFF|NO|N|IGNORE|NOTFOUND|*-NOTFOUND) ;;
    *) movies=ON; break ;;
  esac
done
env "${cmake_env[@]}" cmake -S "$root" -B "$native" -G Ninja \
  "-DCMAKE_BUILD_TYPE=$configuration" \
  '-DCMAKE_INSTALL_RPATH=$ORIGIN' -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON \
  -DAETHERKIRI_LINUX_SYSTEM_DEPENDENCIES=ON \
  -DAETHERKIRI_RUNTIMES_DEFAULT=OFF -DAETHERKIRI_ENABLE_ONSCRIPTER=ON \
  "-DAETHERKIRI_ENABLE_KRKR2=$kirikiri" \
  "-DAETHERKIRI_ENABLE_SYSTEM3=${AETHERKIRI_ENABLE_SYSTEM3:-OFF}" \
  "-DAETHERKIRI_ENABLE_XSYSTEM35=${AETHERKIRI_ENABLE_XSYSTEM35:-OFF}" \
  "-DAETHERKIRI_ENABLE_XSYSTEM4=${AETHERKIRI_ENABLE_XSYSTEM4:-OFF}" \
  "-DAETHERKIRI_ENABLE_WA2=$wa2" "-DAETHERKIRI_ENABLE_MINORI=$minori" \
  "-DAETHERKIRI_ENABLE_BGI=$bgi" \
  "-DAETHERKIRI_ENABLE_SYSTEMNNN=$systemnnn" \
  "-DAETHERKIRI_ENABLE_SOFTPAL_RUNTIME=$softpal" \
  "-DAETHERKIRI_SOFTPAL_DIR=${AETHERKIRI_SOFTPAL_DIR:-$root/packages/AetherSoftPal}" \
  "-DAETHERKIRI_ENABLE_RFVP=${AETHERKIRI_ENABLE_RFVP:-OFF}" \
  "-DAETHERKIRI_ENABLE_CMVS=${AETHERKIRI_ENABLE_CMVS:-OFF}" \
  "-DAETHERKIRI_ENABLE_N2SYSTEM=${AETHERKIRI_ENABLE_N2SYSTEM:-OFF}" \
  "-DAETHERKIRI_N2SYSTEM_DIR=${AETHERKIRI_N2SYSTEM_DIR:-$root/packages/AetherN2System}" \
  "-DAETHERKIRI_N2SYSTEM_FFMPEG_ROOT=${AETHERKIRI_N2SYSTEM_FFMPEG_ROOT:-}" \
  "-DAETHERKIRI_ENABLE_ENTISGLS=${AETHERKIRI_ENABLE_ENTISGLS:-OFF}" \
  "-DAETHERKIRI_ENABLE_RENPY=$renpy" \
  "-DBUILD_NATIVE_HOST_MOVIES=$movies" "-DBUILD_NATIVE_HOST_FLASH=$flash" \
  "-DBUILD_NATIVE_HOST_PROVIDER_MEDIA=$provider_media" \
  -DAETHERKIRI_ENABLE_INTERNAL=OFF \
  -DBUILD_GODOT_EXTENSION=OFF -DBUILD_TOOLS=OFF -DENABLE_TESTS=OFF \
  -DBUILD_NATIVE_HOST=ON -DBUILD_NATIVE_HOST_SHARED=ON "${cmake_args[@]}"
env "${cmake_env[@]}" cmake --build "$native" --target "${targets[@]}" --parallel "${AETHER_BUILD_JOBS:-$(nproc)}"
printf '%s\n' "$flash" > "$native/flash-runtime-publish.txt"
printf '%s\n' "$renpy_sdk" > "$native/renpy-runtime-publish.txt"

if [[ "$kirikiri" == ON ]]; then
  python3 "$app/native/linux/stage_kirikiri.py" "$native" "$prefix"
fi

if [[ "$native_only" == false ]]; then
  cd "$app"
  AETHERKIRI_ENABLE_KRKR2="$kirikiri" "${FLUTTER_BIN:-flutter}" build linux "--$mode"
fi
