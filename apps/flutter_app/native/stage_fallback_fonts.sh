#!/usr/bin/env bash
set -eu

fonts="$(cd "$(dirname "$0")/../../godot_app/assets/fonts" && pwd)"
destination="$1/font-fallbacks"
mkdir -p "$destination"
cp "$fonts/aetherkiri-runtime-symbols.ttf" "$destination/"
cp "$fonts/NotoSansSymbols2-OFL.txt" "$destination/"
