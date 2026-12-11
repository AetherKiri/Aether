"""Generate a Majiro project with an original input and save scenario."""

import argparse
import binascii
from pathlib import Path
import struct


WIDTH, HEIGHT = 64, 48
INITIAL = 0xC8642C
AFTER_INPUT = 0x38AC4C
RESTORED = 0x3650C4
SAVE_FLAG = binascii.crc32(b"#fixture_seen@GLOBAL")


def call(function, *values):
    arguments = bytearray()
    for value in values:
        if isinstance(value, str):
            data = value.encode("ascii") + b"\0"
            arguments += struct.pack("<HH", 0x801, len(data)) + data
        else:
            arguments += struct.pack("<Hi", 0x800, value)
    return arguments + struct.pack("<HIH", 0x835, function, len(values))


def fill(color):
    # Draw an opaque color into ReMajiro's default frontbuffer.
    return (
        call(0xD01BE374, color, HEIGHT, WIDTH, 0, 0, 1)
        + call(0x2399D761, 1)
    )


def object_code():
    init = struct.pack("<H", 0x82B)
    wait_frame = call(0x4662E95D)
    restored = fill(RESTORED) + wait_frame + call(0x4D2D4277, "Fixture save restored.")
    first_run = (
        fill(INITIAL)
        + wait_frame
        + call(0x008ACBC0)  # Wait for the primary input mask.
        + struct.pack("<Hi", 0x800, 1)
        + struct.pack("<HHIH", 0x210, 0, SAVE_FLAG, 0)
        + fill(AFTER_INPUT)
        + struct.pack("<Hi", 0x82C, len(restored))
    )
    idle = wait_frame + struct.pack("<Hi", 0x82C, -len(wait_frame) - 6)
    code = (
        init
        + struct.pack("<HHIH", 0x802, 0, SAVE_FLAG, 0)
        + struct.pack("<Hi", 0x82D, len(first_run))
        + first_run
        + restored
        + idle
    )
    return (
        b"MajiroObjV1.000\0"
        + struct.pack("<IIIIII", len(init), 0, 1,
                      binascii.crc32(b"$init@GLOBAL"), 0, len(code))
        + code
    )


def scenario():
    environment = f"CLIENT_WIDTH {WIDTH}\nCLIENT_HEIGHT {HEIGHT}\nTITLEBAR Aether Majiro Fixture\n"
    members = {"start.mjo": object_code(), "majiro.env": environment.encode("ascii")}
    names = b"".join(name.encode("ascii") + b"\0" for name in members)
    names_offset = 28 + 12 * len(members)
    data_offset = names_offset + len(names)
    header = b"MajiroArcV2.000\0" + struct.pack("<III", len(members), names_offset, data_offset)
    table = bytearray()
    for name, content in members.items():
        table += struct.pack("<III", binascii.crc32(name.encode("ascii")), data_offset, len(content))
        data_offset += len(content)
    return header + table + names + b"".join(members.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    (args.output / "scenario.arc").write_bytes(scenario())


if __name__ == "__main__":
    main()
