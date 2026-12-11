#!/usr/bin/env python3
"""Verify the Flutter APK contains a complete native runtime for its selected ABI."""

import argparse
import hashlib
from io import BytesIO
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile


ABI_DETAILS = {
    "arm64-v8a": ("aarch64-linux-android", "AArch64"),
    "x86_64": ("x86_64-linux-android", "Advanced Micro Devices X86-64"),
}
FLUTTER_LIBRARIES = {"libflutter.so", "libapp.so", "libVkLayer_khronos_validation.so"}
REQUIRED = {
    "libaether_flutter_android.so",
    "libaether_native_host.so",
    "libc++_shared.so",
    "libengine_api.so",
    "libflutter.so",
}
SAVE_ARCHIVE_NOTICE_ROOT = "assets/licenses/save-archives/"
SAVE_ARCHIVE_NOTICES = {
    SAVE_ARCHIVE_NOTICE_ROOT + "AetherUnzip.txt",
    *(f"{SAVE_ARCHIVE_NOTICE_ROOT}vcpkg/{port}.txt" for port in (
        "brotli", "bzip2", "libarchive", "libiconv", "liblzma", "lz4", "openssl", "zlib", "zstd",
    )),
}
N2SYSTEM_LIBRARIES = {
    "libaether_n2system.so",
    "libaether_n2system_freetype.so",
    "libaether_n2system_media.so",
    "libaether_n2system_openal.so",
}
N2SYSTEM_NOTICE_DIR = "assets/licenses/n2system/"
N2SYSTEM_VELDRID_NOTICE = "assets/aether-n2system-veldrid-license.txt"
N2SYSTEM_NOTICES = {
    N2SYSTEM_VELDRID_NOTICE,
    *(f"{N2SYSTEM_NOTICE_DIR}{name}" for name in (
        "AetherN2System.txt",
        "FFmpeg.AutoGen.txt",
        "OpenAL-CS.txt",
        "fonts/LICENSE",
        "fonts/LICENSE.en",
        "fonts/LICENSE_E.mplus",
        "fonts/LICENSE_J.mplus",
        *(f"native/{port}.txt" for port in (
            "brotli", "bzip2", "ffmpeg", "fmt", "freetype", "libiconv", "libpng", "openal-soft", "zlib",
        )),
    )),
}
ENTISGLS_NOTICE_ROOT = "assets/licenses/entisgls/"
ENTISGLS_NOTICES = {
    f"{ENTISGLS_NOTICE_ROOT}{name}"
    for name in (
        "EntisGLS/license.txt",
        "vendor/sdl3/LICENSE.txt",
        "vendor/sdl3-provenance.json",
        "vendor/official-loquaty/LICENSE",
        "vendor/official-tinygltf/LICENSE",
        "vendor/kirikiroid2/LICENSE",
        "vendor/kirikiroid2/tjs2/LICENSE",
        "vendor/kirikiroid2/ncbind/LICENSE",
        *(f"vcpkg/{port}.txt" for port in (
            "boost-locale", "brotli", "bzip2", "freetype", "libpng", "lua",
            "nlohmann-json", "oniguruma", "openssl", "zlib", "zstd",
        )),
    )
}
EXHIBIT_NOTICE_ROOT = "assets/licenses/exhibit/"
EXHIBIT_NOTICES = {
    EXHIBIT_NOTICE_ROOT + "stb_image.txt",
    *(f"{EXHIBIT_NOTICE_ROOT}vcpkg/{port}.txt" for port in (
        "boost-locale", "brotli", "bzip2", "ffmpeg", "fmt", "freetype", "libiconv",
        "libogg", "libpng", "libvorbis", "lua", "nlohmann-json", "openal-soft",
        "openssl", "sdl2", "spdlog", "zlib", "zstd",
    )),
}
MAJIRO_LIBRARY = "libaether_majiro_runtime.so"
CMVS_LIBRARY = "libaether_cmvs_android_runtime.so"
DYNAMIC_PROVIDERS = {MAJIRO_LIBRARY, CMVS_LIBRARY}
CMVS_NOTICE_ROOT = "assets/licenses/cmvs/"
CMVS_RUST_NOTICE_ROOT = CMVS_NOTICE_ROOT + "rust/"
CMVS_NOTICES = {
    CMVS_NOTICE_ROOT + "LICENSE-APACHE",
    CMVS_NOTICE_ROOT + "LICENSE-MIT",
    CMVS_RUST_NOTICE_ROOT + "cargo-packages.txt",
    CMVS_RUST_NOTICE_ROOT + "rust-std-COPYRIGHT.html",
}
MAGES_NOTICE_ROOT = "assets/licenses/mages/"
MAGES_RESOURCES = {"assets/aether-mages-data.zip", "assets/aether-mages-data.sha256"}
MAGES_NOTICES = {
    MAGES_NOTICE_ROOT + name for name in (
        "LICENSE", "THIRDPARTY.md", "AetherKrkr.txt", "AetherUnzip.txt", "atrac9.txt", "magic_enum.txt",
        *(f"vcpkg/{port}.txt" for port in (
            "avcpp", "boost-circular-buffer", "brotli", "bzip2", "concurrentqueue", "dav1d", "ffmpeg",
            "fmt", "fribidi", "freetype", "glm", "harfbuzz", "libarchive", "libass", "libiconv", "liblzma",
            "libogg", "libpng", "libvorbis", "libwebp", "lz4", "openal-soft", "openssl", "pugixml",
            "readerwriterqueue", "sdl3", "toml11", "unordered-dense", "utfcpp", "zlib", "zstd",
        )),
    )
}
MAJIRO_NOTICE_ROOT = "assets/licenses/majiro/"
MAJIRO_RUST_NOTICE_ROOT = MAJIRO_NOTICE_ROOT + "rust/"
MAJIRO_NOTICES = {
    MAJIRO_NOTICE_ROOT + "ReMajiro.txt",
    MAJIRO_NOTICE_ROOT + "AetherUnzip.txt",
    MAJIRO_RUST_NOTICE_ROOT + "cargo-packages.txt",
    MAJIRO_RUST_NOTICE_ROOT + "rust-std-COPYRIGHT.html",
    *(f"{MAJIRO_NOTICE_ROOT}vcpkg/{port}.txt" for port in (
        "brotli", "bzip2", "ffmpeg", "freetype", "libarchive", "libiconv", "liblzma",
        "libpng", "lz4", "openal-soft", "openssl", "zlib", "zstd",
    )),
}
SIGLUS_NOTICE_ROOT = "assets/licenses/siglus/"
SIGLUS_RUST_NOTICE_ROOT = SIGLUS_NOTICE_ROOT + "rust/"
SIGLUS_NOTICES = {
    SIGLUS_NOTICE_ROOT + "AetherSiglus.txt",
    SIGLUS_NOTICE_ROOT + "AetherKrkr.txt",
    SIGLUS_NOTICE_ROOT + "vcpkg/libjpeg-turbo.txt",
    SIGLUS_NOTICE_ROOT + "vcpkg/openal-soft.txt",
    SIGLUS_RUST_NOTICE_ROOT + "cargo-packages.txt",
    SIGLUS_RUST_NOTICE_ROOT + "rust-std-COPYRIGHT.html",
}
QLIE_NOTICE_ROOT = "assets/licenses/qlie/"
QLIE_NOTICES = {
    f"{QLIE_NOTICE_ROOT}vcpkg/{port}.txt" for port in (
        "boost-locale", "brotli", "bzip2", "ffmpeg", "fmt", "freetype", "libiconv", "libjpeg-turbo",
        "liblzma", "libogg", "libpng", "libvorbis", "openal-soft", "openssl", "spdlog", "zlib",
    )
}
SOFTPAL_NOTICE_ROOT = "assets/licenses/softpal/"
SOFTPAL_NOTICES = {
    *(SOFTPAL_NOTICE_ROOT + name for name in ("AetherSoftPal.txt", "stb_image.txt", "stb_image_write.txt")),
    *(f"{SOFTPAL_NOTICE_ROOT}vcpkg/{port}.txt" for port in (
        "boost-locale", "brotli", "bzip2", "ffmpeg", "fmt", "freetype", "libiconv", "libogg", "libpng",
        "libvorbis", "lua", "nlohmann-json", "openal-soft", "openssl", "sdl2", "sdl2-mixer", "spdlog", "zlib", "zstd",
    )),
}
ADVHD_NOTICE_ROOT = "assets/licenses/advhd/"
ADVHD_NOTICES = {
    *(ADVHD_NOTICE_ROOT + name for name in ("Lua51.txt", "Lua53.txt", "aPultra.txt")),
    *(f"{ADVHD_NOTICE_ROOT}vcpkg/{port}.txt" for port in (
        "boost-locale", "ffmpeg", "freetype", "libflac", "libiconv", "libjpeg-turbo", "liblzma", "libogg",
        "libpng", "libsndfile", "libvorbis", "lua", "mpg123", "openal-soft", "openssl", "opus", "sdl2", "sdl2-mixer",
        "spdlog", "zlib", "zstd",
    )),
}
RFVP_INIT = "aether_rfvp_android_initialize"
RFVP_LIBRARY = "libaether_rfvp_runtime.so"
RFVP_CLIENTS = {"libaether_flutter_android.so", "libaether_native_host.so"}
RFVP_NOTICE_ROOT = "assets/licenses/rfvp/"
RFVP_NOTICES = {
    RFVP_NOTICE_ROOT + name for name in (
        "rfvp-MPL-2.0.txt", "NOTICE-SOURCES.md", "cargo-packages.txt", "rust-std/COPYRIGHT-library.html",
        "cargo/na_wmv_player/COPYING.LGPL-2.1", "cargo/na_wmv_player/NOTICE.md",
    )
}
BGI_NOTICE_ROOT = "assets/licenses/bgi/"
KAGUYA_NOTICE_ROOT = "assets/licenses/kaguya/"
SYSTEMC_NOTICE_ROOT = "assets/licenses/systemc/"
ESCUDE_NOTICE_ROOT = "assets/licenses/escude/"
YURIS_NOTICE_ROOT = "assets/licenses/yuris/"
CATSYSTEM2_NOTICE_ROOT = "assets/licenses/catsystem2/"
ARTEMIS_NOTICE_ROOT = "assets/licenses/artemis/"
PROVIDER_SAVE_NOTICES = {
    "AetherUnzip.txt",
    *(f"vcpkg/{port}.txt" for port in (
        "boost-locale", "brotli", "bzip2", "ffmpeg", "fmt", "freetype", "libarchive", "libiconv",
        "liblzma", "libogg", "libpng", "libvorbis", "lua", "lz4", "mpg123", "openal-soft", "openssl",
        "sdl2", "sdl2-mixer", "zlib", "zstd",
    )),
}
BGI_NOTICES = {BGI_NOTICE_ROOT + name for name in PROVIDER_SAVE_NOTICES | {"aPultra.txt"}}
KAGUYA_NOTICES = {KAGUYA_NOTICE_ROOT + name for name in PROVIDER_SAVE_NOTICES}
SYSTEMC_NOTICES = {
    SYSTEMC_NOTICE_ROOT + name for name in PROVIDER_SAVE_NOTICES | {
        "vcpkg/libjpeg-turbo.txt", "vcpkg/libspng.txt", "vcpkg/wavpack.txt",
    }
}
ESCUDE_NOTICES = {
    ESCUDE_NOTICE_ROOT + name for name in PROVIDER_SAVE_NOTICES | {"aPultra.txt", "vcpkg/oniguruma.txt"}
}
YURIS_NOTICES = {
    YURIS_NOTICE_ROOT + name for name in PROVIDER_SAVE_NOTICES | {"aPultra.txt", "vcpkg/libjpeg-turbo.txt"}
}
CATSYSTEM2_NOTICES = {
    CATSYSTEM2_NOTICE_ROOT + name for name in (
        "AetherKrkr.txt", "AetherUnzip.txt", "aPultra.txt",
        *(f"vcpkg/{port}.txt" for port in (
            "boost-locale", "brotli", "bzip2", "ffmpeg", "fmt", "freetype", "libarchive", "libiconv",
            "libjpeg-turbo", "liblzma", "libogg", "libpng", "libvorbis", "lz4", "nlohmann-json",
            "openal-soft", "openssl", "tinyxml2", "zlib", "zstd",
        )),
    )
}
ARTEMIS_NOTICES = {
    ARTEMIS_NOTICE_ROOT + name for name in (
        "AetherKrkr.txt", "AetherUnzip.txt", "Lua.txt", "Pluto.txt", "cubism/LICENSE.md", "cubism/NOTICE.md",
        *(f"vcpkg/{port}.txt" for port in (
            "boost-locale", "brotli", "bzip2", "curl", "ffmpeg", "fmt", "freetype", "libarchive",
            "libiconv", "libjpeg-turbo", "liblzma", "libogg", "libpng", "libvorbis", "lz4",
            "openal-soft", "openssl", "spdlog", "zlib", "zstd",
        )),
    )
}
RENPY_LIBRARIES = {"libaether_renpy_android.so", "librenpython.so"}
RENPY_ASSETS = {
    "assets/aether_renpy_runtime.zip",
    "assets/aether_renpy_runtime.sha256",
    *(f"assets/aether_renpy_host/{name}" for name in ("embedded.py", "host.py", "overlay.rpy")),
}


def verify_rust_notices(archive, asset_names, root, runtime, embedded_packages=()):
    packages = archive.read(root + "cargo-packages.txt").decode("utf-8").splitlines()
    if not packages or packages != sorted(set(packages)):
        raise ValueError(f"Expected a sorted, nonempty {runtime} Cargo package inventory")
    cargo = root + "cargo/"
    entries = {name[len(cargo):].split("/", 1)[0]
               for name in asset_names if name.startswith(cargo)
               and not name.endswith("/")}
    if entries != set(packages).union(embedded_packages):
        raise ValueError(f"{runtime} Cargo package inventory does not match packaged notices")


def verify(abi: str, ndk: Path, apk: Path, renpy: bool = False, n2system: bool = False,
           entisgls: bool = False, majiro: bool = False, exhibit: bool = False,
           siglus: bool = False, softpal: bool = False, cmvs: bool = False, mages: bool = False,
           bgi: bool = False, kaguya: bool = False, systemc: bool = False, escude: bool = False,
           yuris: bool = False, catsystem2: bool = False, artemis: bool = False,
           save_archives: bool = False, advhd: bool = False, rfvp: bool = False, qlie: bool = False,
           majiro_opensl: bool = False) -> None:
    if majiro_opensl and not majiro:
        raise ValueError("The OpenSL ES variant requires Majiro")
    if catsystem2 and abi != "arm64-v8a":
        raise ValueError("CatSystem2 requires the Android arm64-v8a SDK")
    if advhd and abi != "arm64-v8a":
        raise ValueError("ADVHD requires the Android arm64-v8a SDK")
    triple, machine = ABI_DETAILS[abi]
    prebuilt, = (ndk / "toolchains/llvm/prebuilt").iterdir()
    readelf = prebuilt / "bin/llvm-readelf"
    platform_libs = prebuilt / "sysroot/usr/lib" / triple / "24"
    system_libraries = {path.name for path in platform_libs.glob("*.so")}
    api_26_system_libraries = {path.name for path in (platform_libs.parent / "26").glob("*.so")}
    api_26_providers = {CMVS_LIBRARY} if majiro_opensl else DYNAMIC_PROVIDERS
    with zipfile.ZipFile(apk) as archive, tempfile.TemporaryDirectory() as folder:
        entries = [entry for entry in archive.namelist() if re.fullmatch(r"lib/[^/]+/[^/]+\.so", entry)]
        abis = {entry.split("/")[1] for entry in entries}
        if abis != {abi} or len(entries) != len(set(entries)):
            raise ValueError(f"Expected a single native slice for {abi}, found {sorted(abis)}")
        libraries = {Path(entry).name for entry in entries}
        if missing := REQUIRED - libraries:
            raise ValueError(f"Missing Flutter or Aether library: {sorted(missing)}")
        asset_names = set(archive.namelist())
        if advhd and "libSDL2.so" not in libraries:
            raise ValueError("ADVHD audio requires the SDL2 runtime library")
        if not advhd and any(entry.startswith(ADVHD_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected ADVHD notices in the opt-out APK")
        host = archive.read(f"lib/{abi}/libaether_native_host.so")
        if advhd != (b"runtime=advhd renderer=gles\0" in host):
            raise ValueError(f"Unexpected native ADVHD GLES provider state for advhd={advhd}")
        # The provider is linked into the host and its registration symbol is hidden.
        if qlie != (b"invalid QLIE runtime\0" in host):
            raise ValueError(f"Unexpected native QLIE provider state for qlie={qlie}")
        if not qlie and any(entry.startswith(QLIE_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected QLIE notices in the opt-out APK")
        if rfvp != (RFVP_LIBRARY in libraries):
            raise ValueError(f"Unexpected RFVP library state for rfvp={rfvp}")
        if not rfvp and any(entry.startswith(RFVP_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected RFVP notices in the opt-out APK")
        if entisgls != ("libaether_entisgls_runtime.so" in libraries):
            raise ValueError(f"Unexpected EntisGLS library state for entisgls={entisgls}")
        if not entisgls and any(entry.startswith(ENTISGLS_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected EntisGLS notices in the opt-out APK")
        if not exhibit and any(entry.startswith(EXHIBIT_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected ExHIBIT notices in the opt-out APK")
        if exhibit and "libSDL2.so" not in libraries:
            raise ValueError("ExHIBIT audio requires the SDL2 runtime library")
        if majiro != (MAJIRO_LIBRARY in libraries):
            raise ValueError(f"Unexpected Majiro library state for majiro={majiro}")
        if not majiro and any(entry.startswith(MAJIRO_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected Majiro notices in the opt-out APK")
        if cmvs != (CMVS_LIBRARY in libraries):
            raise ValueError(f"Unexpected CMVS library state for cmvs={cmvs}")
        if not cmvs and any(entry.startswith(CMVS_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected CMVS notices in the opt-out APK")
        if not mages and (MAGES_RESOURCES & asset_names or
                          any(entry.startswith(MAGES_NOTICE_ROOT) for entry in asset_names)):
            raise ValueError("Unexpected MAGES resources or notices in the opt-out APK")
        if not siglus and any(entry.startswith(SIGLUS_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected Siglus notices in the opt-out APK")
        if softpal and "libSDL2.so" not in libraries:
            raise ValueError("SoftPal audio requires the SDL2 runtime library")
        if not softpal and any(entry.startswith(SOFTPAL_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected SoftPal notices in the opt-out APK")
        if not bgi and any(entry.startswith(BGI_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected BGI notices in the opt-out APK")
        if not kaguya and any(entry.startswith(KAGUYA_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected KaGuYa notices in the opt-out APK")
        if not systemc and any(entry.startswith(SYSTEMC_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected SystemC notices in the opt-out APK")
        if not escude and any(entry.startswith(ESCUDE_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected Escu:de notices in the opt-out APK")
        if not yuris and any(entry.startswith(YURIS_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected YU-RIS notices in the opt-out APK")
        if not catsystem2 and any(entry.startswith(CATSYSTEM2_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected CatSystem2 notices in the opt-out APK")
        if not artemis and any(entry.startswith(ARTEMIS_NOTICE_ROOT) for entry in asset_names):
            raise ValueError("Unexpected Artemis notices in the opt-out APK")
        n2system = n2system or bool(N2SYSTEM_LIBRARIES & libraries)
        if n2system and (missing := N2SYSTEM_LIBRARIES - libraries):
            raise ValueError(f"Missing N2System runtime library: {sorted(missing)}")
        renpy = renpy or bool(RENPY_LIBRARIES & libraries)
        if renpy and (missing := RENPY_LIBRARIES - libraries):
            raise ValueError(f"Missing Ren'Py runtime library: {sorted(missing)}")
        for entry in entries:
            path = Path(archive.extract(entry, folder))
            # Check Aether's closure against the same NDK/API used for compilation.
            # Flutter's own binaries may select newer system APIs at runtime.
            flags = ["-h", "-d"] if path.name not in FLUTTER_LIBRARIES else ["-h"]
            rfvp_init = rfvp and path.name in {"libaether_flutter_android.so", RFVP_LIBRARY}
            if rfvp_init:
                flags.extend(("--dyn-syms", "--wide"))
            metadata = subprocess.check_output([str(readelf), *flags, str(path)], text=True)
            actual_machine = re.search(r"^\s*Machine:\s*(.+)$", metadata, re.MULTILINE)
            if not actual_machine or actual_machine.group(1) != machine:
                raise ValueError(f"{path.name} does not target {abi}")
            if rfvp_init:
                section = "UND" if path.name == "libaether_flutter_android.so" else r"\d+"
                if not re.search(rf"\bGLOBAL\s+DEFAULT\s+{section}\s+{RFVP_INIT}(?:@\S+)?$",
                                 metadata, re.MULTILINE):
                    raise ValueError(f"{path.name} is missing the RFVP Android initialization link")
            needed = set(re.findall(r"\(NEEDED\).+?\[([^\]]+)\]", metadata))
            if path.name in RFVP_CLIENTS and rfvp != (RFVP_LIBRARY in needed):
                raise ValueError(f"{path.name} has an unexpected RFVP dependency")
            if path.name == RFVP_LIBRARY and "libengine_api.so" not in needed:
                raise ValueError("RFVP is missing the shared engine API dependency")
            if linked := DYNAMIC_PROVIDERS & needed:
                raise ValueError(f"{path.name} directly links optional Android providers: {sorted(linked)}")
            allowed_system = api_26_system_libraries if path.name in api_26_providers else system_libraries
            if path.name in api_26_providers and "libaaudio.so" not in needed:
                raise ValueError(f"Missing AAudio dependency in {path.name}")
            if majiro_opensl and path.name == MAJIRO_LIBRARY:
                if "libOpenSLES.so" not in needed or "libaaudio.so" in needed:
                    raise ValueError(f"Expected OpenSL ES dependency in {path.name}, found {sorted(needed)}")
            if mages and path.name == "libaether_native_host.so" and not {"libEGL.so", "libGLESv3.so"} <= needed:
                raise ValueError("MAGES requires the Android EGL and GLES libraries")
            if missing := needed - libraries - allowed_system:
                raise ValueError(f"{path.name} has unstaged dependencies: {sorted(missing)}")
        required_assets = {
            "assets/aetherkiri-runtime-cjk.otf",
            "assets/font-fallbacks/aetherkiri-runtime-symbols.ttf",
            "assets/font-fallbacks/NotoSansSymbols2-OFL.txt",
            "assets/licenses/Figtree.txt",
            "assets/licenses/NotoSansCJK.txt",
            "assets/aether_tyrano_host.js",
            "assets/flutter_assets/assets/godot/ui/astryx/library_selected.svg",
            "assets/flutter_assets/assets/godot/fonts/Figtree-Regular.ttf",
        }
        if save_archives:
            required_assets.update(SAVE_ARCHIVE_NOTICES)
        if renpy:
            required_assets.update(RENPY_ASSETS)
        if n2system:
            required_assets.update(N2SYSTEM_NOTICES)
        if entisgls:
            required_assets.update(ENTISGLS_NOTICES)
        if exhibit:
            required_assets.update(EXHIBIT_NOTICES)
        if majiro:
            required_assets.update(MAJIRO_NOTICES)
        if cmvs:
            required_assets.update(CMVS_NOTICES)
        if mages:
            required_assets.update(MAGES_RESOURCES | MAGES_NOTICES)
        if qlie:
            required_assets.update(QLIE_NOTICES)
        if siglus:
            required_assets.update(SIGLUS_NOTICES)
        if softpal:
            required_assets.update(SOFTPAL_NOTICES)
        if advhd:
            required_assets.update(ADVHD_NOTICES)
        if rfvp:
            required_assets.update(RFVP_NOTICES)
        if bgi:
            required_assets.update(BGI_NOTICES)
        if kaguya:
            required_assets.update(KAGUYA_NOTICES)
        if systemc:
            required_assets.update(SYSTEMC_NOTICES)
        if escude:
            required_assets.update(ESCUDE_NOTICES)
        if yuris:
            required_assets.update(YURIS_NOTICES)
        if catsystem2:
            required_assets.update(CATSYSTEM2_NOTICES)
        if artemis:
            required_assets.update(ARTEMIS_NOTICES)
        if missing := required_assets - asset_names:
            raise ValueError(f"Missing assets: {sorted(missing)}")
        if majiro:
            verify_rust_notices(archive, asset_names, MAJIRO_RUST_NOTICE_ROOT, "Majiro")
        if cmvs:
            verify_rust_notices(archive, asset_names, CMVS_RUST_NOTICE_ROOT, "CMVS")
        if rfvp:
            verify_rust_notices(archive, asset_names, RFVP_NOTICE_ROOT, "RFVP", {"na_wmv_player"})
        if mages:
            data = archive.read("assets/aether-mages-data.zip")
            digest = archive.read("assets/aether-mages-data.sha256").decode("ascii").strip()
            if hashlib.sha256(data).hexdigest() != digest:
                raise ValueError("MAGES engine data does not match its digest")
            with zipfile.ZipFile(BytesIO(data)) as mages_data:
                entries = mages_data.namelist()
                if ("gamedefinitions.lua" not in entries or
                        any(not any(name.startswith(prefix) for name in entries)
                            for prefix in ("profiles/", "resources/", "shaders/"))):
                    raise ValueError("Incomplete MAGES engine data")
        if siglus:
            verify_rust_notices(archive, asset_names, SIGLUS_RUST_NOTICE_ROOT, "Siglus")
            bundled_font = archive.read("assets/aetherkiri-runtime-cjk.otf")
            native_host = Path(folder) / "lib" / abi / "libaether_native_host.so"
            if bundled_font not in native_host.read_bytes():
                raise ValueError("Siglus is missing the bundled OFL fallback font")
        if not n2system and (
            N2SYSTEM_VELDRID_NOTICE in asset_names or
            any(name.startswith(N2SYSTEM_NOTICE_DIR) for name in asset_names)
        ):
            raise ValueError("Found N2System notices without the N2System runtime libraries")
        print(f"Verified {abi} native libraries in {apk}: {', '.join(sorted(libraries))}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("abi", choices=ABI_DETAILS)
    parser.add_argument("ndk", type=Path)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--renpy", action="store_true")
    parser.add_argument("--n2system", action="store_true", help="require the dynamic N2System runtime libraries")
    parser.add_argument("--entisgls", action="store_true", help="require the EntisGLS runtime library")
    parser.add_argument("--exhibit", action="store_true", help="require ExHIBIT audio and third-party notices")
    parser.add_argument("--majiro", action="store_true", help="require the Majiro runtime library")
    parser.add_argument("--majiro-opensl", action="store_true", help="verify the API 24 Majiro OpenSL ES variant")
    parser.add_argument("--cmvs", action="store_true", help="require the API 26 CMVS runtime library")
    parser.add_argument("--mages", action="store_true", help="require MAGES engine assets and notices")
    parser.add_argument("--qlie", action="store_true", help="require the QLIE provider and its third-party notices")
    parser.add_argument("--siglus", action="store_true", help="require Siglus third-party notices")
    parser.add_argument("--softpal", action="store_true", help="require SoftPal audio and notices")
    parser.add_argument("--bgi", action="store_true", help="require BGI third-party notices")
    parser.add_argument("--kaguya", action="store_true", help="require KaGuYa third-party notices")
    parser.add_argument("--systemc", action="store_true", help="require SystemC third-party notices")
    parser.add_argument("--escude", action="store_true", help="require Escu:de third-party notices")
    parser.add_argument("--yuris", action="store_true", help="require YU-RIS third-party notices")
    parser.add_argument("--catsystem2", action="store_true", help="require CatSystem2 third-party notices")
    parser.add_argument("--artemis", action="store_true", help="require Artemis third-party notices")
    parser.add_argument("--save-archives", action="store_true", help="require save archive notices")
    parser.add_argument("--advhd", action="store_true", help="require the ADVHD provider and its notices")
    parser.add_argument("--rfvp", action="store_true", help="require the RFVP provider and its notices")
    args = parser.parse_args()
    verify(args.abi, args.ndk, args.apk, args.renpy, args.n2system, args.entisgls,
           args.majiro, args.exhibit, args.siglus, args.softpal, args.cmvs, args.mages, args.bgi,
           args.kaguya, args.systemc, args.escude, args.yuris, args.catsystem2, args.artemis,
           args.save_archives, args.advhd, args.rfvp, args.qlie, args.majiro_opensl)
