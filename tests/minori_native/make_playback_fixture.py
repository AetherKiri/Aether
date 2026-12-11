"""Generate asset-free Minori PAZ archives for the Flutter playback test."""

import argparse
import base64
import ctypes
import json
from pathlib import Path
import re
import struct
import zlib


def pad_block(data):
    return data + bytes(-len(data) % 8)


class Blowfish:
    def __init__(self, library):
        crypto = ctypes.CDLL(str(library))
        self.key_type = ctypes.c_uint32 * (18 + 1024)
        self.set_key = crypto.BF_set_key
        self.set_key.argtypes = [
            ctypes.POINTER(self.key_type), ctypes.c_int, ctypes.c_char_p
        ]
        self.set_key.restype = None
        self.encrypt_block = crypto.BF_encrypt
        self.encrypt_block.argtypes = [
            ctypes.POINTER(ctypes.c_uint32), ctypes.POINTER(self.key_type)
        ]
        self.encrypt_block.restype = None

    def encrypt(self, data, key):
        schedule = self.key_type()
        self.set_key(ctypes.byref(schedule), len(key), key)
        block = (ctypes.c_uint32 * 2)()
        output = bytearray()
        for left, right in struct.iter_unpack("<II", data):
            block[:] = (left, right)
            self.encrypt_block(block, ctypes.byref(schedule))
            output.extend(struct.pack("<II", *block))
        return output


def make_paz(entries, keys, cipher):
    index_key, data_key = keys
    resources = [(name.encode("cp932") + b"\0", data) for name, data in entries.items()]
    index_size = 4 + sum(len(name) + struct.calcsize("<QIIIi") for name, _ in resources)
    index_size += -index_size % 8
    offset = 0x24 + index_size
    index = bytearray(struct.pack("<i", len(entries)))
    payload = bytearray()
    for name, content in resources:
        compressed = zlib.compress(content)
        padded = pad_block(compressed)
        index.extend(name)
        index.extend(struct.pack("<QIIIi", offset, len(content), len(compressed), len(padded), 1))
        payload.extend(cipher.encrypt(padded, data_key))
        offset += len(padded)
    return bytes(0x20) + struct.pack("<I", index_size) + cipher.encrypt(pad_block(index), index_key) + payload


def solid_png(width, height, color):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    raw = (b"\0" + bytes(color) * width) * height
    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--crypto", type=Path, required=True, help="path to libcrypto")
    parser.add_argument("--movie", type=Path, help="optional 160×120 AVI for the playback test")
    parser.add_argument("output", type=Path, help="path to the Flutter dart-defines JSON file")
    options = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    profile = (root / "packages/AetherMinori/src/profile.rs").read_text(encoding="utf-8")
    keys_start = profile.index("const SUPIPARA_ARCHIVE_KEYS")
    keys_end = profile.index("pub static SUPIPARA_ARCHIVE_PROFILE", keys_start)
    keys = {
        name: (bytes.fromhex(index), bytes.fromhex(data))
        for name, index, data in re.findall(
            r'archive: "(sys|scr)",\s*index: "([A-F0-9]+)",\s*data: Some\("([A-F0-9]+)"\)',
            profile[keys_start:keys_end],
        )
    }
    # Resource names and hit regions match the provider's Supipara profile.
    # Every image is generated here and the scenario is original.
    images = {
        "topMenu1.png": (1280, 720, (35, 62, 86, 255)),
        "msgPanel.png": (1280, 184, (25, 31, 48, 255)),
        "pauseAnimeNextPage.png": (72, 8, (255, 211, 110, 255)),
        "gameMenuBack.png": (180, 172, (45, 58, 92, 255)),
        "gameMenuSkip.png": (52, 39, (116, 194, 194, 255)),
        "gameMenuQSave.png": (50, 51, (116, 194, 194, 255)),
        "gameMenuSystem.png": (36, 27, (116, 194, 194, 255)),
        "gameMenuLoad.png": (33, 34, (116, 194, 194, 255)),
        "gameMenuSave.png": (37, 37, (116, 194, 194, 255)),
        "saveloadBase.png": (1280, 720, (228, 216, 220, 255)),
        "saveloadSave.png": (96, 24, (170, 123, 125, 255)),
        "saveloadLoad.png": (96, 24, (170, 123, 125, 255)),
        "saveload_Page1.png": (96, 24, (184, 154, 155, 255)),
    }
    movie_command = ".movie 9989 teaser.avi 160 120 t\n" if options.movie else ""
    scenario = f"""\
.panel 1
{movie_command}.message 100  語り手 テストです
.select 港:HARBOR 山:MOUNTAIN
.label HARBOR
.message 101   港に着いた
.goto END
.label MOUNTAIN
.message 102   山に着いた
.label END
.message 103   帰り道
.end
""".encode("cp932")
    cipher = Blowfish(options.crypto)
    sys_paz = make_paz({name: solid_png(*image) for name, image in images.items()}, keys["sys"], cipher)
    scripts = {"test.sc": scenario}
    if options.movie:
        scripts["teaser.avi"] = options.movie.read_bytes()
    scr_paz = make_paz(scripts, keys["scr"], cipher)
    options.output.write_text(json.dumps({
        "AETHER_EXPECT_MINORI": "true",
        "AETHER_EXPECT_MINORI_MOVIE": "true" if options.movie else "false",
        "AETHER_MINORI_SYS_PAZ": base64.b64encode(sys_paz).decode("ascii"),
        "AETHER_MINORI_SCR_PAZ": base64.b64encode(scr_paz).decode("ascii"),
    }), encoding="utf-8")


if __name__ == "__main__":
    main()
