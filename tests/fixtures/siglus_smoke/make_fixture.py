"""Build an original Siglus scene that exercises choice input and local saves."""

import sys
from pathlib import Path
from struct import pack, pack_into


def words(*values):
    return pack("<" + "i" * len(values), *values)


def line(number):
    return b"\x01" + words(number)


def call(elements, args=(), returns=0, named=()):
    op = b"\x08" + b"".join(b"\x02" + words(10, value) for value in elements)
    op += b"".join(b"\x02" + words(form, value) for form, value in args)
    return op + b"\x30" + words(
        0, len(args), *(form for form, _ in reversed(args)), len(named), *reversed(named), returns
    )


def scene(code, strings, labels):
    header = bytearray(132)
    string_index = len(header) + len(code)
    body = bytearray(code)
    strings_data = bytearray()
    count = 0
    for index, value in enumerate(strings):
        utf16 = value.encode("utf-16-le")
        units = len(utf16) // 2
        body += words(count, units)
        count += units
        mask = (28807 * index) & 0xffff
        for offset in range(0, len(utf16), 2):
            strings_data.extend(pack("<H", int.from_bytes(utf16[offset:offset + 2], "little") ^ mask))
    string_base = len(header) + len(body)
    body += strings_data
    flags = len(header) + len(body)
    body += words(42)
    label_index = len(header) + len(body)
    body += words(*labels)
    end = len(header) + len(body)
    for at in range(3, len(header) // 4, 2):
        pack_into("<i", header, at * 4, end)
    for at, value in enumerate((132, 132, len(code), string_index, len(strings), string_base, len(strings),
                                label_index, len(labels), label_index, len(labels))):
        pack_into("<i", header, at * 4, value)
    pack_into("<ii", header, 31 * 4, flags, 1)
    return header + body


def pack_start(chunk):
    name = "start".encode("utf-16-le")
    header_size = 92
    names_at = header_size + 8
    index = names_at + len(name)
    data = index + 8
    header = words(header_size, *([header_size, 0] * 6), header_size, 1, names_at, 1, index, 1, data, 1, 0, 0)
    return header + words(0, len(name) // 2) + name + words(0, len(chunk)) + chunk


game = Path(sys.argv[1])
platform_dialogs = "--platform-dialogs" in sys.argv[2:]
game.mkdir(parents=True, exist_ok=False)
(game / "save_chs").mkdir()
(game / "Gameexe.ini").write_text("""#GAMENAME="Aether Siglus Fixture"
#SCREEN_SIZE=640,360
#START_SCENE="start",0
#MWND.CNT=1
#MWND.000.WINDOW_POS=50,100
#MWND.000.WINDOW_SIZE=300,200
#MWND.000.MESSAGE_POS=8,14
#MWND.000.MOJI_CNT=15,5
#MWND.000.MOJI_SIZE=20
#MWND.000.MOJI_SPACE=0,4
""" + ('#TWITTER.INITIAL_TWEET_TEXT="Aether Siglus sharing fixture"\n' if platform_dialogs else ""),
    encoding="utf-8",
)

# The dialog's cancel response lets the VM reach the selection. A disabled
# middle item keeps the first and third rows distinct.
prompt = line(10) + call([63, 327]) + call([71], [(10, 0)])
strings = ["Observe the comet", "Unavailable", "Reload the save"]
if platform_dialogs:
    strings.extend(["aether-siglus-cancel", "aether-siglus-parity", "png", "bmp"])
    dialogs = line(1) + call([63, 4], [(10, 1)]) + call([63, 316])
    for filename, extension, decision in [(3, 5, b"\x11"), (4, 5, b"\x12"), (4, 6, b"\x12")]:
        dialogs += call([63, 314], [(20, filename), (20, extension), (10, 1)], 10, named=(0,))
        dialogs += decision + words(2)
    dialogs += call([63, 315], [(20, 4), (20, 6), (10, 1)], 10, named=(0,))
    dialogs += b"\x12" + words(2)
    dialogs += call([63, 327]) + call([63, 334]) + call([63, 334])
    dialogs += call([63, 4], [(10, 0)])
    prompt = dialogs + prompt
prompt += call([19], [(20, 0), (20, 1), (10, 2), (20, 2)], 10)
prompt += words(0) + b"\x12" + words(1)

# If the player chooses Reload, restore the first slot. When the slot is
# missing, wait in the fallback branch and leave the second slot untouched.
prompt += line(90) + call([63, 256], [(10, 0)] * 4) + call([24, 0]) + b"\x16"

# The first choice creates a savepoint and writes slot 0. On either a fresh
# visit or a restore, advancing the key wait writes slot 1.
checkpoint = line(11) + call([36]) + call([63, 249], [(10, 0), (10, 1), (10, 0)], 10)
checkpoint += line(12) + call([24, 0])
if platform_dialogs:
    # The second slot proves the deciding input reached the VM as a joypad.
    checkpoint += call([63, 333], returns=10) + b"\x12" + words(2)
checkpoint += line(13) + call([63, 249], [(10, 1), (10, 1), (10, 0)], 10)
checkpoint += call([24, 0]) + b"\x16"
code = prompt + checkpoint
labels = [0, len(prompt)]
if platform_dialogs:
    labels.append(len(code))
    code += line(99) + b"\x16"
chunk = scene(code, strings, labels)
(game / "Scene.pck").write_bytes(pack_start(chunk))
