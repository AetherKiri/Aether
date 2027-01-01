extends SceneTree

const CursorState := preload("res://scripts/runtime_cursor_state.gd")

func _initialize() -> void:
    _test_cursor_files()
    var cursor := CursorState.new()
    assert(cursor.mouse_mode(true) == Input.MOUSE_MODE_VISIBLE)
    cursor.request(false)
    assert(cursor.mouse_mode(true) == Input.MOUSE_MODE_HIDDEN)
    # Leaving the play surface/focus or opening a host modal releases the
    # cursor, even when the game never sends a corresponding show request.
    assert(cursor.mouse_mode(false) == Input.MOUSE_MODE_VISIBLE)
    assert(cursor.mouse_mode(true) == Input.MOUSE_MODE_HIDDEN)
    cursor.request(true)
    assert(cursor.mouse_mode(true) == Input.MOUSE_MODE_VISIBLE)
    cursor.request(false)
    cursor.reset()
    assert(cursor.mouse_mode(true) == Input.MOUSE_MODE_VISIBLE)
    assert(not cursor.active)
    print("Runtime cursor ownership PASS")
    quit()

const WindowsCursor := preload("res://scripts/majiro_cursor.gd")

func _chunk(tag: String, bytes: PackedByteArray) -> PackedByteArray:
    return tag.to_ascii_buffer() + PackedInt32Array([bytes.size()]).to_byte_array() + bytes

func _test_cursor_files() -> void:
    var cur := PackedByteArray()
    cur.resize(70)
    cur.encode_u16(2, 2)
    cur.encode_u16(4, 1)
    cur[6] = 2
    cur[7] = 1
    cur.encode_u32(14, 48)
    cur.encode_u32(18, 22)
    cur.encode_u32(22, 40)
    cur.encode_u32(26, 2)
    cur.encode_u32(30, 2)
    cur.encode_u16(34, 1)
    cur.encode_u16(36, 16)
    assert(WindowsCursor.decode_windows_cursor(cur).is_empty())
    # Two 8-bit pixels with two palette entries, XOR and AND rows.
    cur.resize(78)
    cur.encode_u32(14, 56)
    cur.encode_u16(36, 8)
    cur.encode_u32(54, 2)
    assert(WindowsCursor.decode_windows_cursor(cur).hotspot == Vector2i.ZERO)
    var icons := "fram".to_ascii_buffer() + _chunk("icon", cur)
    cur[10] = 1
    icons.append_array(_chunk("icon", cur))
    var header := PackedInt32Array([36, 2, 2, 0, 0, 0, 0, 10, 1]).to_byte_array()
    var ani := _chunk("RIFF", "ACON".to_ascii_buffer() + _chunk("anih", header) + _chunk("LIST", icons))
    for bias in [8, 4]:
        ani.encode_u32(4, ani.size() - bias)
        var a := WindowsCursor.decode_windows_cursor(ani)
        assert(a.frames.size() == 2)
        assert(a.frames[1].hotspot == Vector2i(1, 0))
        assert(WindowsCursor.frame_at(a, 166666) == 0)
        assert(WindowsCursor.frame_at(a, 166667) == 1)
        assert(WindowsCursor.frame_at(a, 333334) == 0)
    header.encode_u32(32, 3)
    var rate := _chunk("rate", PackedInt32Array([3, 9]).to_byte_array())
    var order := _chunk("seq ", PackedInt32Array([1, 0]).to_byte_array())
    var body := "ACON".to_ascii_buffer() + _chunk("anih", header) + rate + order + _chunk("LIST", icons)
    var sequence := WindowsCursor.decode_windows_cursor(_chunk("RIFF", body))
    assert(sequence.frames[0].hotspot == Vector2i(1, 0))
    assert(WindowsCursor.frame_at(sequence, 50000) == 1)
    assert(WindowsCursor.frame_at(sequence, 200000) == 0)
    assert(WindowsCursor.decode_windows_cursor(ani.slice(0, ani.size() - 4)).is_empty())
    ani.encode_u32(72, 999999)
    assert(WindowsCursor.decode_windows_cursor(ani).is_empty())
