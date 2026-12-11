#!/usr/bin/env bash
set -euo pipefail

frameworks_dir="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
resources_dir="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
mkdir -p "$frameworks_dir" "$resources_dir"
frameworks=(AetherFlutterNative.framework)
entisgls_framework=AetherEntisGLS.framework
if [[ "$(cat "$AETHER_FLUTTER_NATIVE_DIR/entisgls-runtime.txt")" == "$entisgls_framework" ]]; then
    frameworks+=("$entisgls_framework")
    ln -sf aetherkiri-runtime-cjk.otf "$resources_dir/default.otf"
else
    rm -rf "$frameworks_dir/$entisgls_framework"
    rm -f "$resources_dir/default.otf"
fi

renpy_sdk="$(cat "$AETHER_FLUTTER_NATIVE_DIR/renpy-runtime-publish.txt")"
rm -rf "$resources_dir/renpy-runtime" "$resources_dir/renpy-host" \
    "$frameworks_dir/AetherRenpy.framework" "$frameworks_dir/MetalANGLE.framework"
if [[ -n "$renpy_sdk" ]]; then
    sdk_source="$(cd "$SRCROOT/../../.." && pwd)"
    /usr/bin/ditto "$renpy_sdk/renpy-runtime" "$resources_dir/renpy-runtime"
    mkdir -p "$resources_dir/renpy-host"
    cp "$sdk_source/apps/godot_app/renpy_runtime/"{embedded.py,host.py,overlay.rpy} "$resources_dir/renpy-host/"
    read -r -a architectures <<< "${ARCHS:-}"
    platform=IOS
    if [[ "$PLATFORM_NAME" == iphonesimulator ]]; then platform=IOSSIMULATOR; fi
    for native in AetherRenpy MetalANGLE; do
        src="$renpy_sdk/Frameworks/$native.framework"
        target="$frameworks_dir/$native.framework"
        if (( ${#architectures[@]} )); then
            xcrun lipo "$src/$native" -verify_arch "${architectures[@]}"
        fi
        actual="$(xcrun vtool -show-build "$src/$native" | awk '$1 == "platform" { print $2 }' | sort -u)"
        if [[ "$actual" != "$platform" ]]; then
            echo "error: The Ren'Py framework $native must target $PLATFORM_NAME." >&2
            exit 1
        fi
        /usr/bin/ditto "$src" "$target"
        if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
            /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$target"
        fi
    done
fi

for framework in "${frameworks[@]}"; do
    source_dir="$AETHER_FLUTTER_NATIVE_DIR/$framework"
    destination="$frameworks_dir/$framework"
    if [[ ! -d "$source_dir" ]]; then
        echo "error: Build the native iOS frameworks with apps/flutter_app/build_ios.sh." >&2
        exit 1
    fi
    if [[ "$framework" == AetherFlutterNative.framework ]]; then
        rm -rf "$destination/mages-data"
    fi
    /usr/bin/ditto "$source_dir" "$destination"
    if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
        /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination"
    fi
done
