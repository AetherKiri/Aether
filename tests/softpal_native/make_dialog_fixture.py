"""Generate original SoftPal games for native platform and save tests."""

from argparse import ArgumentParser
from pathlib import Path
from struct import pack, pack_into


def words(*values):
    return pack("<" + "I" * len(values), *values)


def call(command, *operands):
    stack = b"".join(words(0x1001F, operand) for operand in operands)
    return stack + words(0x10017, command, 0)


def table(signature, length, count=0):
    data = bytearray(length)
    data[:12] = signature
    pack_into("<I", data, 12, count)
    return data


def screen(file_id):
    return call(0x30020, 1280, 720, 0, 0, file_id, 0)


def game(case, http_url=None, movie=None):
    text = table(b"_TEXT_LIST__", 16)
    count = 0

    def label(message):
        nonlocal count
        offset = len(text)
        text.extend(words(0) + message.encode("cp932") + b"\x00")
        count += 1
        pack_into("<I", text, 12, count)
        return offset

    def confirm(prompt):
        return call(0x120085, 4, title, label(prompt))

    title = label("SoftPal fixture")
    script = b"Sv20" + words(0, 12) + screen(0)
    quit_game = words(0x10015)
    points = table(b"_POINT_LIST_", 16)
    memory = table(b"_MEM_LIST___", 16)
    if case == "dialog":
        script += call(0x9002A, 1, 0)
        script += call(0x120010, label("SoftPal window fixture"))
        script += call(0xF0001, label("Continue playback?"))
        script += screen(1) + confirm("Choose a response") + quit_game
    elif case == "media":
        script += call(0xB0000, 0, 2)
        script += call(0xF0001, label("Media complete")) + quit_game
    elif case == "file":
        extension = label("txt")
        picker_title = label("Export fixture")
        initial_name = label("aether-softpal-fixture-6abcde49.txt")
        result = 0x40000000
        script += call(0x120089, extension, picker_title, initial_name, 0, 0x1A)
        script += words(0x1000C, result, 1, 0x1000A, 1, result)
        script += call(0xF0001, label("File accepted")) + quit_game
        cancel = len(script) - 12
        script += call(0xF0001, label("File cancelled")) + quit_game
        points = table(b"_POINT_LIST_", 16, 1) + words(cancel)
    elif case == "document":
        extension = label("txt")
        destination = 0x40000001
        result = 0x40000000
        script += words(0x10001, destination, 1, 0x1001B, destination, 28)
        script += call(0x120088, extension, label("Open original document"), label("original.txt"), 0, 0x00)
        script += words(0x1000C, result, 1, 0x1000A, 1, result)
        script += call(0xF0001, label("Input accepted"))
        script += call(0x120089, extension, label("Export original document"), label(""), 0, 0x00)
        script += words(0x1000C, result, 1, 0x1000A, 1, result)
        script += call(0x12008A, destination)
        for line in ("SoftPal export\\n", "Second write.\\n"):
            script += call(0x120037, label(line), destination)
            written = len(line.replace("\\n", "\r\n").encode("cp932"))
            script += words(0x1000C, result, written, 0x1000A, 2, result)
        script += call(0xF0001, label("Document written")) + quit_game
        cancelled = len(script) - 12
        script += call(0xF0001, label("Document cancelled")) + quit_game
        failed = len(script) - 12
        script += call(0xF0001, label("Document write failed")) + quit_game
        points = table(b"_POINT_LIST_", 16, 2) + words(failed, cancelled)
    elif case == "editor":
        result = 0x40000000
        script += call(0x120016, 28, 54, 345, 280, 300, 2, label("初期"))
        poll = len(script) - 12
        script += call(0x70005) + call(0x90036, 13)
        script += words(0x1000A, 1, result)
        script += call(0x120018) + words(0x1000A, 1, result)
        script += call(0x120017) + call(0x120002)
        script += words(0x1000A, 2, result)
        script += call(0x12008F, label("立絵"))
        script += call(0x12008B, 10, 20, 2) + words(0x1000A, 2, result)
        script += call(0xF0001, label("Editor changes accepted")) + quit_game
        failed = len(script) - 12
        script += call(0xF0001, label("Editor changes were not accepted")) + quit_game
        points = table(b"_POINT_LIST_", 16, 2) + words(failed, poll)
    elif case == "http":
        result, destination = 0x40000000, 0x40000001
        script += words(0x10001, destination, 1, 0x1001B, destination, 28)
        script += call(0x120082, destination, label(http_url + "/redirect?fixture=1"))
        script += words(0x1000C, result, 0, 0x1000A, 1, result)
        script += call(0xF0001, destination)
        script += call(0x120082, destination, label(http_url + "/oversize"))
        script += words(0x1000D, result, 0, 0x1000A, 1, result)
        script += call(0xF0001, label("Oversize response rejected")) + quit_game
        failed = len(script) - 12
        script += call(0xF0001, label("Unexpected HTTP response")) + quit_game
        points = table(b"_POINT_LIST_", 16, 1) + words(failed)
    else:
        result = 0x40000000
        script += confirm("Start a new game?")
        script += words(0x1000C, result, 6, 0x1000A, 1, result)
        script += screen(1) + call(0x120036) + confirm("Write the current checkpoint?")
        script += words(0x1000C, result, 6, 0x1000A, 2, result)
        script += call(0xA0000, 1, 0) + call(0xF0001, label("Slot written"))
        finish = len(script) - 12
        script += quit_game
        load = len(script) - 12
        script += call(0xA0001, 0) + quit_game
        points = table(b"_POINT_LIST_", 16, 2) + words(finish, load)
        memory = table(b"_MEM_LIST___", 0x1000)

    file_count = 3 if case == "media" else 2
    files = table(b"_FILE_LIST__", 16 + 32 * file_count, file_count)
    files[16:25] = b"#FF123456"
    files[48:57] = b"#FF34725B"
    contents = {
        "FILE.DAT": files,
        "MEM.DAT": memory,
        "POINT.DAT": points,
        "SCRIPT.SRC": script,
        "TEXT.DAT": text,
    }
    if case == "media":
        files[80:89] = b"movie.wmv"
        contents["movie.wmv"] = movie
    return contents


def archive(entries):
    data = bytearray(0x804 + len(entries) * 40)
    data[:4] = b"PAC "
    pack_into("<I", data, 8, len(entries))
    for index, (name, contents) in enumerate(entries.items()):
        entry = 0x804 + index * 40
        data[entry:entry + len(name)] = name.encode("ascii")
        pack_into("<II", data, entry + 32, len(contents), len(data))
        data.extend(contents)
    data.extend(b"EOF ")
    return data


if __name__ == "__main__":
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("--case", choices=("dialog", "file", "document", "editor", "http", "media", "save"), default="dialog")
    parser.add_argument("--http-url")
    parser.add_argument("--movie", type=Path)
    args = parser.parse_args()
    if args.case == "http" and not args.http_url:
        parser.error("--http-url is required with --case http")
    if args.case == "media" and not args.movie:
        parser.error("--movie is required with --case media")
    args.output.mkdir(parents=True, exist_ok=True)
    movie = args.movie.read_bytes() if args.case == "media" else None
    (args.output / "data.pac").write_bytes(archive(game(args.case, args.http_url, movie)))
