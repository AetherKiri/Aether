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
