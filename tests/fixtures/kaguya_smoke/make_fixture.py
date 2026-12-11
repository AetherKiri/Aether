import base64
import json
from pathlib import Path
from struct import pack, pack_into
import sys
import zlib

def u16(*values):
    return pack("<" + "H" * len(values), *values)

def i32(*values):
    return pack("<" + "i" * len(values), *values)

def text(value):
    data = value.encode("utf-16-le")
    return u16(len(data)) + data

def link(volume, members):
    volume = volume.encode("ascii")
    archive = b"LINK6" + u16(0) + bytes([len(volume)]) + volume
    for member, payload in members:
        name = member.encode("utf-16-le")
        archive += i32(15 + len(name) + len(payload)) + bytes(9) + u16(len(name)) + name + payload
    return archive + i32(0)

def cmd(op, data=b""):
    return u16(op, len(data) + 4) + data

game = Path(sys.argv[1])
game.mkdir(parents=True, exist_ok=False)
start_name = "スタート.scr"
width, height = 800, 600
parameters = b"[SCR-PARAMS]v05.4" + u16(0) + i32(width, height) + bytes(1)
parameters += text("Moon Observatory") + text("") + text("Aether fixture") + bytes(1)
parameters += text("Alex") + text("Sam")
parameters += bytes([2]) + text("scr.arc") + text("") + text("vrm.arc") + text("")
parameters += i32(0, 0, 0, 0) + bytes(3) + i32(0, 0) + bytes(1)
parameters += i32(0, 0) + text("") + i32(0, 0, 0, 0, 0)
parameters += i32(1) + text(start_name) + bytes(1) + i32(0, 0, 0, 0)
(game / "params.dat").write_bytes(parameters)

lines = [b"Moonrise over the observatory.", b"The sky is clear tonight."]
messages = b"[SCR-MESSAGE]ver4.0" + bytes(2) + i32(0, 0, len(lines))
for line in lines:
    entry = i32(len(line)) + line + bytes(1)
    messages += i32(len(entry)) + entry
messages += i32(len(lines)) + i32(-1) + bytes([1]) + i32(0)
messages += i32(-1) + bytes([1]) + i32(1)
(game / "message.dat").write_bytes(messages)

first = cmd(7, i32(0, -1, -1))
script = first + cmd(7, i32(1, -1, -1)) + cmd(4)
scr = b"[SCR-Ver5.2]" + i32(len(script)) + script
scr += b"[SAVE]" + i32(2, 16, 16 + len(first)) + b"[LAYER]" + i32(0)
(game / "scr.arc").write_bytes(link("scr", [(start_name, scr)]))

def bitmap(rgb, width=width, height=height):
    pixels = bytes(reversed(rgb)) * width * height
    header = b"BM" + i32(54 + len(pixels), 0, 54)
    header += i32(40, width, height) + u16(1, 24) + i32(0, len(pixels), 0, 0, 0, 0)
    return header + pixels

def button(x, y, color):
    return b"AP-2" + i32(x, y, 64, 32, 32) + bytes((*reversed(color), 255)) * 64 * 32

(game / "vrm.arc").write_bytes(link("vrm", [
    ("タイトル画面.bmp", bitmap((18, 31, 56))),
    ("メッセージ板.alp", bitmap((48, 29, 14))),
    ("タ画面はじめ.alp", button(200, 170, (64, 169, 200))),
    ("メッセmenuノーマル.alp", button(680, 480, (0, 192, 64))),
    ("メッセmenuオフ.alp", button(680, 480, (0, 192, 64))),
    ("メッセmenuターゲット.alp", button(680, 480, (0, 192, 64))),
]))

def name(s):
    return s.encode("utf-16le") + bytes(2)
# Resource-only fixture. There is no executable code or import table.
menu = u16(0, 0) + u16(0x90) + name("Story commands")
menu += u16(0x10) + name("File (&F)")
menu += u16(0, 0x8009) + name("Quick save")
menu += u16(0x80, 0x800a) + name("Quick load")
menu += u16(0x80, 0x8014) + name("About KaGuYa")
executable = bytearray(0x200 + 0x300)
struct_fields = [
    ("<H", 0, 0x5a4d), ("<I", 60, 0x80), ("<I", 0x80, 0x4550),
    ("<HH", 0x84, 0x14c, 1), ("<H", 0x94, 224), ("<H", 0x98, 0x10b),
    ("<II", 0x98 + 112, 0x1000, 0x300),
    ("<III", 0x98 + 224 + 12, 0x1000, 0x300, 0x200),
    ("<HII", 0x200 + 14, 1, 4, 0x80000018),
    ("<HII", 0x200 + 0x18 + 14, 1, 128, 0x80000030),
    ("<HII", 0x200 + 0x30 + 14, 1, 1041, 0x48),
    ("<II", 0x200 + 0x48, 0x1060, len(menu)),
]
for field, offset, *values in struct_fields:
    pack_into(field, executable, offset, *values)
executable[0x260:0x260 + len(menu)] = menu
(game / "start.exe").write_bytes(executable)

if len(sys.argv) > 2:
    files = {path.name: base64.b64encode(path.read_bytes()).decode("ascii")
             for path in sorted(game.iterdir())}
    fixture = base64.b64encode(zlib.compress(json.dumps(files).encode())).decode("ascii")
    Path(sys.argv[2]).write_text(json.dumps({"AETHER_KAGUYA_FIXTURE": fixture}) + "\n")
