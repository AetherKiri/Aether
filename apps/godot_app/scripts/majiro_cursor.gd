extends RefCounted

static func load_cursor(path: String) -> Dictionary:
    return decode_cursor(FileAccess.get_file_as_bytes(path))

static func decode_cursor(data: PackedByteArray) -> Dictionary:
    if data.size() < 22 or data.decode_u16(0) != 0 or data.decode_u16(2) != 2:
        return {}
    var count := data.decode_u16(4)
    if count < 1 or count > (data.size() - 6) / 16:
        return {}
    var best := {}
    var best_score := 1000000
    for i in range(count):
        var entry := 6 + i * 16
        var width := data[entry] if data[entry] != 0 else 256
        var height := data[entry + 1] if data[entry + 1] != 0 else 256
        var hotspot := Vector2i(data.decode_u16(entry + 4), data.decode_u16(entry + 6))
        var length := data.decode_u32(entry + 8)
        var start := data.decode_u32(entry + 12)
        var score := absi(width - 32) + absi(height - 32)
        if score >= best_score or width > 256 or height > 256 or hotspot.x >= width or hotspot.y >= height:
            continue
        if length < 8 or start < 6 + count * 16 or start + length > data.size():
            continue
        var body := data.slice(start, start + length)
        var image: Image
        if body.slice(0, 8) == PackedByteArray([137, 80, 78, 71, 13, 10, 26, 10]):
            image = Image.new()
            if image.load_png_from_buffer(body) != OK:
                continue
        else:
            image = _read_dib(body, width, height)
        if image == null or image.get_size() != Vector2i(width, height):
            continue
        best = {"texture": ImageTexture.create_from_image(image), "hotspot": hotspot}
        best_score = score
    return best

static func _read_dib(data: PackedByteArray, width: int, height: int) -> Image:
    if data.size() < 40:
        return null
    var header := data.decode_u32(0)
    var bits := data.decode_u16(14)
    if header < 40 or header > data.size() or data.decode_s32(4) != width or data.decode_s32(8) != height * 2:
        return null
    if data.decode_u16(12) != 1 or data.decode_u32(16) != 0 or bits not in [1, 4, 8, 24, 32]:
        return null
    var colors := data.decode_u32(32)
    if colors == 0 and bits <= 8:
        colors = 1 << bits
    var begin := header + 4 * colors
    var pitch := ((width * bits + 31) >> 5) * 4
    var mask_pitch := ((width + 31) >> 5) * 4
    var mask := begin + height * pitch
    if mask + height * mask_pitch > data.size():
        return null
    var rgba := PackedByteArray()
    rgba.resize(width * height * 4)
    var has_alpha := false
    for y in range(height):
        var src := begin + (height - 1 - y) * pitch
        for x in range(width):
            var at := src + ((x * bits) >> 3)
            if bits <= 8:
                var index := (data[at] >> (8 - bits - (x * bits) % 8)) & ((1 << bits) - 1)
                if index >= colors:
                    return null
                at = header + index * 4
            var pixel := (y * width + x) * 4
            rgba[pixel] = data[at + 2]
            rgba[pixel + 1] = data[at + 1]
            rgba[pixel + 2] = data[at]
            if bits == 32:
                rgba[pixel + 3] = data[at + 3]
                has_alpha = has_alpha or rgba[pixel + 3] != 0
    if not has_alpha:
        for y in range(height):
            var src := mask + (height - 1 - y) * mask_pitch
            for x in range(width):
                var transparent := (data[src + (x >> 3)] & (128 >> (x % 8))) != 0
                rgba[(y * width + x) * 4 + 3] = 0 if transparent else 255
    return Image.create_from_data(width, height, false, Image.FORMAT_RGBA8, rgba)

# RIFF ACON stores CUR files in LIST/fram. Durations are in 1/60 s units.
# Keep decoded textures alive for the lifetime of the pointer, including when
# the pointer leaves the play surface and comes back.
static func decode_windows_cursor(data: PackedByteArray) -> Dictionary:
    if data.size() < 12 or data.decode_u32(0) != 0x46464952: # RIFF
        return decode_cursor(data)
    # Some Win32 cursor editors include the size field in the top-level count.
    # Every nested chunk still has to end inside the actual byte buffer.
    if data.size() > 524288 or data.decode_u32(4) not in [data.size() - 8, data.size() - 4] or data.decode_u32(8) != 0x4e4f4341: # ACON
        return {}
    var frames: Array[Dictionary] = []
    var header := PackedByteArray()
    var rates := PackedByteArray()
    var order := PackedByteArray()
    var position := 12
    while position < data.size():
        if position + 8 > data.size():
            return {}
        var tag := data.slice(position, position + 4).get_string_from_ascii()
        var size := data.decode_u32(position + 4)
        position += 8
        var end := position + size
        if end + (size & 1) > data.size():
            return {}
        match tag:
            "anih":
                if not header.is_empty() or size != 36 or data.decode_u32(position) != 36:
                    return {}
                header = data.slice(position, end)
            "rate", "seq ":
                if size == 0 or size > 4096 or size % 4 != 0:
                    return {}
                if tag == "rate":
                    rates = data.slice(position, end)
                else:
                    order = data.slice(position, end)
            "LIST":
                if size >= 4 and data.decode_u32(position) == 0x6d617266: # fram
                    var offset := position + 4
                    while offset < end:
                        if offset + 8 > end:
                            return {}
                        var length := data.decode_u32(offset + 4)
                        var next := offset + 8 + length + (length & 1)
                        if next > end:
                            return {}
                        if data.decode_u32(offset) == 0x6e6f6369: # icon
                            if frames.size() >= 64:
                                return {}
                            var frame := decode_cursor(data.slice(offset + 8, offset + 8 + length))
                            if frame.is_empty():
                                return {}
                            frames.append(frame)
                        offset = next
        position = end + (size & 1)
    if header.is_empty() or frames.is_empty() or header.decode_u32(4) != frames.size():
        return {}
    var flags := header.decode_u32(32)
    var steps := header.decode_u32(8)
    if (flags & 1) == 0 or steps == 0 or steps > 1024:
        return {}
    if (flags & 2) != 0:
        if order.size() != steps * 4:
            return {}
    elif steps != frames.size():
        return {}
    if not rates.is_empty() and rates.size() != steps * 4:
        return {}
    var timeline: Array[Dictionary] = []
    var ends := PackedInt64Array()
    var total := 0
    for step in steps:
        var index := order.decode_u32(step * 4) if (flags & 2) != 0 else step
        var duration := rates.decode_u32(step * 4) if not rates.is_empty() else header.decode_u32(28)
        if index >= frames.size() or duration < 1 or duration > 36000:
            return {}
        total += duration
        timeline.append(frames[index])
        ends.append(total)
    var result := timeline[0].duplicate()
    result["frames"] = timeline
    result["ends"] = ends
    return result

static func frame_at(cursor: Dictionary, elapsed_usec: int) -> int:
    var ends: PackedInt64Array = cursor.ends
    var tick := floori(maxi(0, elapsed_usec) * 0.000060) % ends[-1]
    return ends.bsearch(tick + 1)
