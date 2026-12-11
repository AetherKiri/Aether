#!/usr/bin/env bash
set -euo pipefail

frameworks_dir="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources_dir="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$frameworks_dir" "$resources_dir"

python3 "$AETHER_ROOT/tools/stage_n2system_runtime.py" \
    --manifest "$AETHER_NATIVE_LIB_DIR/n2system-runtime-publish.txt" \
    --destination "$frameworks_dir/n2system-runtime" --macos-bundle

libraries=(libaether_native_host.dylib libaether_flash_session.dylib libengine_api.dylib)
for library in "${libraries[@]}"; do
    cp "$AETHER_NATIVE_LIB_DIR/$library" "$frameworks_dir/$library"
done
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
    shopt -s nullglob
    for library in "${libraries[@]/#/$frameworks_dir/}" "$frameworks_dir"/n2system-runtime/*.dylib; do
        /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$library"
    done
fi

cp "$AETHER_ROOT/apps/godot_app/assets/fonts/aetherkiri-runtime-cjk.otf" "$resources_dir/"
