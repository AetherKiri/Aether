"""Create a YU-RIS project with an original animated SWF and PCM soundtrack."""

import argparse
import math
from pathlib import Path
import struct

from make_playback_fixture import place, rect, rectangle, tag


def movie():
    samples = [
        round(math.sin(2 * math.pi * 440 * i / 44100) * 600)
        for i in range(44100 // 4)
    ]
    sound = tag(
        14,
        struct.pack("<HBI", 3, 0x3E, len(samples))
        + struct.pack(f"<{len(samples)}h", *samples),
    )
    show = tag(1)
    body = (
        rect(3200, 2400)
        + struct.pack("<HH", 24 << 8, 24)
        + rectangle(1, (232, 43, 52))
        + rectangle(2, (231, 175, 24))
        + sound
        + tag(15, struct.pack("<HB", 3, 0))
        + place(1)
        + show * 12
        + tag(28, struct.pack("<H", 1))
        + place(2)
        + show * 12
        + tag(0)
    )
    return b"FWS\x07" + struct.pack("<I", 8 + len(body)) + body


SCRIPT = """#SYSTEM_START
CG[ID=story X=0 Y=0 SX=320 SY=180 COLOR=0x173654]
FLASH[FILE="observatory.swf" X=-16 Y=36 SX=96 SY=60 A=0 LOOP=1 END=2000]
WAIT[FRAME=5]
FLASH[PAUSE=1]
WAIT[FRAME=16]
FLASH[PAUSE=0]
WAIT[FRAME=34]
FLASHEND[]
WAIT[FRAME=12]
FLASH[FILE="observatory.swf" X=180 Y=90 SX=80 SY=50 A=0 LOOP=1 END=180]
WAIT[FRAME=20]
FLASH[FILE="missing.swf" X=13 Y=15 SX=60 SY=40 A=0 LOOP=1 END=5000]
WAIT[FRAME=10]
FLASHINFO[PLAY=1 LET=@playing]
IF[@playing==0]
CG[ID=errorHandled X=0 Y=0 SX=1 SY=1 Z=100 COLOR=0x2aaa37]
IFEND[]
LOOP[]
WAIT[FRAME=1]
LOOPEND[]
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    root = parser.parse_args().directory
    files = {
        "observatory.swf": movie(),
        "system/yu-ris.exe": b"Original fixture marker",
        "system/ysconfig.txt": b'PROJECTFOLDER[PROJECTFOLDER="./data"]\n',
        "system/YSCom/YSCom.ycd": b"YSCD",
        "system/data/config/projectconfig.txt": b'SX=320\nSY=180\nSOUND=0\nSCRIPTFILEEXT="yst"\n',
        "system/data/script/system_start.yst": SCRIPT.encode("ascii"),
    }
    for filename, content in files.items():
        path = root / filename
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)


if __name__ == "__main__":
    main()
