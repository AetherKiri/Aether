#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "Usage: $0 path/to/aether-native-save-archive-contract path/to/Godot" >&2
    exit 2
fi
contract="$1"
godot="$2"
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$script_dir/../.." && pwd)"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/aether-save-interop.XXXXXX")"
trap 'rm -r "$fixture"' EXIT
mkdir -p "$fixture/game/中文" "$fixture/imported"
printf '%s' 'saves' > "$fixture/game/slot.aecs2"
printf '%s' 'thumbnail' > "$fixture/game/中文/缩略图.bin"
"$contract" export "$fixture/game" "$fixture/native.zip"
python3 - "$fixture/native.zip" <<'PY'
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as archive:
    entry = archive.getinfo("main/中文/缩略图.bin")
    assert entry.flag_bits & 0x0800
    assert archive.read(entry) == b"thumbnail"
PY
"$godot" --headless --path "$root/apps/godot_app" --script "$script_dir/godot_interop.gd" \
    -- "$fixture/imported" "$fixture/native.zip" "$fixture/godot.zip"
cmp "$fixture/game/slot.aecs2" "$fixture/imported/slot.aecs2"
"$contract" verify "$fixture/game" "$fixture/godot.zip"
mkdir -p "$fixture/native-restored"
printf '%s' 'previous' > "$fixture/native-restored/slot.aecs2"
"$contract" restore "$fixture/native-restored" "$fixture/godot.zip" "$fixture/native-before.zip"
cmp "$fixture/game/slot.aecs2" "$fixture/native-restored/slot.aecs2"
cmp "$fixture/game/中文/缩略图.bin" "$fixture/native-restored/中文/缩略图.bin"
"$contract" verify "$fixture/native-restored" "$fixture/native-before.zip"
