"""Find optional Cubism Core archives for the Unity players we ship."""
import os
from pathlib import Path

# Select the player ABI, which can differ from the machine staging the bundle.
_PLAYER_ABI = {
    "android": "arm64-v8a",
    "ios": "Release-iphoneos",
    "linux": "x86_64",
    "macos": "x86_64",
}


def cubism_archive(platform):
    """An explicit SDK is authoritative, even when it lacks a target archive."""
    sdk = os.environ.get("AETHER_UNITY_CUBISM_SDK")
    if sdk:
        root = Path(sdk).expanduser()
    else:
        enabled = os.environ.get("AETHERKIRI_ENABLE_INTERNAL") or os.environ.get("AETHERKIRI_WITH_INTERNAL", "")
        if enabled.lower() in ("0", "off", "false", "no"):
            return None
        internal = os.environ.get("AETHERKIRI_INTERNAL_DIR")
        package = Path(internal).expanduser() if internal else Path(__file__).resolve().parents[1] / "packages/AetherInternal"
        root = package / "third_party/cubism"
    archive = root / "Core/lib" / platform / _PLAYER_ABI[platform] / "libLive2DCubismCore.a"
    return archive.resolve() if archive.is_file() else None
