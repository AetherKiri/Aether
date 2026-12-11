#!/usr/bin/env bash
set -euo pipefail

frameworks_dir="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources_dir="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$frameworks_dir" "$resources_dir"

python3 "$AETHER_ROOT/tools/stage_n2system_runtime.py" \
    --manifest "$AETHER_NATIVE_LIB_DIR/n2system-runtime-publish.txt" \
    --destination "$frameworks_dir/n2system-runtime" --macos-bundle

exhibit_notices="$(cat "$AETHER_NATIVE_LIB_DIR/exhibit-notices-path.txt")"
if [[ -n "$exhibit_notices" ]]; then
    mkdir -p "$resources_dir/licenses/exhibit"
    rsync -a --delete "$exhibit_notices/" "$resources_dir/licenses/exhibit/"
else
    rm -rf "$resources_dir/licenses/exhibit"
fi

libraries=(libaether_native_host.dylib libaether_flash_session.dylib libengine_api.dylib)
entisgls_library=libaether_entisgls_runtime.dylib
if [[ "$(cat "$AETHER_NATIVE_LIB_DIR/entisgls-runtime.txt")" == "$entisgls_library" ]]; then
    libraries+=("$entisgls_library")
    ln -sf aetherkiri-runtime-cjk.otf "$resources_dir/default.otf"
else
    rm -f "$frameworks_dir/$entisgls_library" "$resources_dir/default.otf"
fi
mages_library=libImpacto.dylib
if [[ -f "$AETHER_NATIVE_LIB_DIR/mages-runtime.txt" &&
      "$(cat "$AETHER_NATIVE_LIB_DIR/mages-runtime.txt")" == "$mages_library" ]]; then
    libraries+=("$mages_library")
    mkdir -p "$resources_dir/mages-data"
    rsync -a --delete "$AETHER_NATIVE_LIB_DIR/mages-data/" "$resources_dir/mages-data/"
else
    rm -f "$frameworks_dir/$mages_library"
    rm -rf "$resources_dir/mages-data"
fi
majiro_library=libaether_majiro_runtime.dylib
if [[ "$(cat "$AETHER_NATIVE_LIB_DIR/majiro-runtime.txt")" == "$majiro_library" ]]; then
    libraries+=("$majiro_library")
else
    rm -f "$frameworks_dir/$majiro_library"
fi
renpy_sdk="$(cat "$AETHER_NATIVE_LIB_DIR/renpy-runtime-publish.txt")"
renpy_native="$frameworks_dir/renpy-runtime"
renpy_resources="$resources_dir/renpy-runtime"
renpy_host="$resources_dir/renpy-host"
if [[ -n "$renpy_sdk" ]]; then
    python3 "$AETHER_ROOT/tools/stage_renpy_bundle.py" macos \
        --runtime "$renpy_sdk" --destination "$TARGET_BUILD_DIR/$WRAPPER_NAME"
    mkdir -p "$renpy_host"
    cp "$AETHER_ROOT/apps/godot_app/renpy_runtime/"{embedded.py,host.py,overlay.rpy} "$renpy_host/"
    libraries+=(libaether_renpy_sdl_hook.dylib)
else
    rm -rf "$renpy_native" "$renpy_resources" "$renpy_host"
    rm -f "$frameworks_dir/libaether_renpy_sdl_hook.dylib"
fi
for library in "${libraries[@]}"; do
    cp "$AETHER_NATIVE_LIB_DIR/$library" "$frameworks_dir/$library"
done
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
    shopt -s nullglob
    for library in "${libraries[@]/#/$frameworks_dir/}" "$frameworks_dir"/n2system-runtime/*.dylib; do
        /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$library"
    done
    for library in "$renpy_native"/*.so "$renpy_native"/mac-universal/*; do
        [[ -f "$library" ]] || continue
        /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$library"
    done
fi

cp "$AETHER_ROOT/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf" "$resources_dir/"
"$SRCROOT/../native/stage_fallback_fonts.sh" "$resources_dir"
