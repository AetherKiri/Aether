#!/usr/bin/env bash
# Stamp the checked-out revision (including PR merge commits), not a branch tip.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
target="$root/apps/godot_app/data/build_commit.txt"
revision="$(git -C "$root" rev-parse --verify HEAD 2>/dev/null || true)"
# Source archives have no .git. Clear any stamp left over from a previous build.
if [[ ! "$revision" =~ ^[0-9a-f]{40}$ && ! "$revision" =~ ^[0-9a-f]{64}$ ]]; then
    revision=""
fi
printf '%s\n' "$revision" > "$target"
