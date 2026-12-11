#!/usr/bin/env bash
set -euo pipefail

framework=AetherFlutterNative.framework
source_dir="$AETHER_FLUTTER_NATIVE_DIR/$framework"
destination="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/$framework"
if [[ ! -d "$source_dir" ]]; then
    echo "error: Build the native iOS framework with apps/flutter_app/build_ios.sh." >&2
    exit 1
fi
mkdir -p "$(dirname "$destination")"
/usr/bin/ditto "$source_dir" "$destination"
if [[ "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination"
fi
