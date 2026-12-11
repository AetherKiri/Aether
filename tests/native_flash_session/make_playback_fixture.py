"""Write an original AVM1 movie that visibly records the first click."""

import argparse
from pathlib import Path
import struct


WIDTH, HEIGHT = 160, 120
TWIPS = 20
READY = (38, 102, 218)
SAVED = (32, 185, 80)
RESTORED = (224, 78, 55)
STORAGE_NAME = "aether-flash-fixture"


class Bits:
    def __init__(self):
        self.bits = ""

    def put(self, value, width):
        self.bits += format(value & ((1 << width) - 1), f"0{width}b")

    def bytes(self):
        padded = self.bits + "0" * (-len(self.bits) % 8)
        return int(padded, 2).to_bytes(len(padded) // 8, "big")


def rect(width, height):
    bounds = Bits()
    size = max(width, height).bit_length() + 1
    bounds.put(size, 5)
    for edge in (0, width, 0, height):
        bounds.put(edge, size)
    return bounds.bytes()


def tag(code, payload=b""):
    size = len(payload)
    length = struct.pack("<I", size) if size >= 63 else b""
    return struct.pack("<H", (code << 6) | min(size, 63)) + length + payload


def rectangle(character, color):
    width, height = WIDTH * TWIPS, HEIGHT * TWIPS
    edges = Bits()
    edges.put(1, 4)  # One fill-index bit.
    edges.put(0, 4)
    edges.put(5, 6)  # MoveTo and FillStyle1.
    edges.put(1, 5)
    edges.put(0, 2)  # Signed x and y.
    edges.put(1, 1)
    for dx, dy in ((width, 0), (0, height), (-width, 0), (0, -height)):
        delta = dx or dy
        size = abs(delta).bit_length() + 1
        edges.put(3, 2)  # Straight edge.
        edges.put(size - 2, 4)
        edges.put(0, 1)  # Only one axis changes.
        edges.put(int(dy != 0), 1)
        edges.put(delta, size)
    edges.put(0, 6)  # EndShape.
    styles = b"\x01\x00" + bytes(color) + b"\x00"
    return tag(2, struct.pack("<H", character) + rect(width, height) + styles + edges.bytes())


def action(code, payload):
    return struct.pack("<BH", code, len(payload)) + payload


def push(*values):
    data = bytearray()
    for value in values:
        if isinstance(value, str):
            data += b"\x00" + value.encode("ascii") + b"\x00"
        elif isinstance(value, bool):
            data += bytes((5, value))
        else:
            data += b"\x07" + struct.pack("<i", value)
    return action(0x96, data)


def get_storage():
    return push(STORAGE_NAME, 1, "SharedObject") + b"\x1c" + push("getLocal") + b"\x52"


def member(name):
    return push(name) + b"\x4e"


def goto(frame):
    return action(0x81, struct.pack("<H", frame))


def save_action():
    # SharedObject.data.seen = true; SharedObject.flush().
    write = get_storage() + member("data") + push("seen", True) + b"\x4f"
    flush = push(0) + get_storage() + push("flush") + b"\x52\x17"
    return write + flush + b"\x07\x00"


def first_frame_action():
    # Return visitors skip directly to frame three.
    flag = get_storage() + member("data") + member("seen")
    fresh = b"\x07\x00"
    return flag + action(0x9D, struct.pack("<h", len(fresh))) + fresh + goto(2) + b"\x07\x00"


def place(character):
    return tag(26, struct.pack("<BHHB", 6, 1, character, 0))


def movie():
    button = tag(7, struct.pack("<HBHHBB", 4, 15, 1, 1, 0, 0) + goto(1) + b"\x07\x00")
    remove = tag(28, struct.pack("<H", 1))
    show = tag(1)
    body = (
        rect(WIDTH * TWIPS, HEIGHT * TWIPS)
        + struct.pack("<HH", 24 << 8, 3)
        + rectangle(1, READY) + rectangle(2, SAVED) + rectangle(3, RESTORED)
        + button + place(4) + tag(12, first_frame_action()) + show
        + remove + place(2) + tag(12, save_action()) + show
        + remove + place(3) + show
        + tag(0)
    )
    return b"FWS\x07" + struct.pack("<I", 8 + len(body)) + body


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(movie())


if __name__ == "__main__":
    main()
