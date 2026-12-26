extends TextureRect

signal first_frame
signal startup_wait_changed(waiting: bool)
signal failed(message: String)
signal exit_requested

enum { REQUEST_FRAME, POINTER_MOVE, POINTER_BUTTON, SCROLL, KEY, FOCUS }

var server := TCPServer.new()
var peer: StreamPeerTCP
var token := PackedByteArray()
var endpoint := ""
var authenticated := false
var input_focused := false
var accepted_at := 0
var disconnected_at := 0
var frame_size := Vector2i.ZERO
var stride := 0
var channel_order := 0
var pixels := PackedByteArray()
var image_texture: ImageTexture
var frame_region := AtlasTexture.new()
var pressed_buttons := {}
var pressed_keys := {}
var _startup_until := 0
var _startup_frames := 0
var _previous_frame_at := 0
var _white_since := -1
var _startup_wait := false

func start(cache: String) -> Error:
    expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
    focus_mode = Control.FOCUS_ALL
    set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    var shader := Shader.new()
    shader.code = "shader_type canvas_item; render_mode unshaded; uniform bool bgra; void fragment() { vec4 c = texture(TEXTURE, UV); COLOR = vec4(bgra ? c.bgr : c.rgb, 1.0); }"
    var colors := ShaderMaterial.new()
    colors.shader = shader
    material = colors
    var error := DirAccess.make_dir_recursive_absolute(cache)
    if error != OK:
        return error
    error = server.listen(0, "127.0.0.1")
    if error != OK:
        return error
    token = Crypto.new().generate_random_bytes(32).hex_encode().to_ascii_buffer()
    endpoint = cache.path_join("embed-%d" % OS.get_process_id())
    var file := FileAccess.open(endpoint, FileAccess.WRITE)
    if file == null:
        return FileAccess.get_open_error()
    error = FileAccess.set_unix_permissions(endpoint, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
    if error != OK:
        file.close()
        return error
    file.store_line(str(server.get_local_port()))
    file.store_buffer(token)
    file.close()
    set_process(true)
    focus_entered.connect(_focus_game)
    focus_exited.connect(_release_input)
    return OK

func _process(_delta: float) -> void:
    if peer == null:
        if not server.is_connection_available():
            return
        peer = server.take_connection()
        peer.set_no_delay(true)
        accepted_at = Time.get_ticks_msec()
    peer.poll()
    if not authenticated:
        if peer.get_available_bytes() >= token.size():
            var received := peer.get_data(token.size())
            if received[0] == OK and received[1] == token:
                authenticated = true
                server.stop()
                # Allow one frame of GPU work to overlap the first receive.
                # Earlier players ignore the prefetch flag and remain valid.
                _request_frame(true)
                return
        elif peer.get_status() == StreamPeerTCP.STATUS_CONNECTED and Time.get_ticks_msec() - accepted_at < 2000:
            return
        peer.disconnect_from_host()
        peer = null
        return
    if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
        # Let the native session report an orderly exit or its own startup error.
        disconnected_at = Time.get_ticks_msec()
        set_process(false)
        return
    if stride == 0:
        if peer.get_available_bytes() < 16:
            return
        var header := peer.get_data(16)
        if header[0] != OK:
            return
        var data: PackedByteArray = header[1]
        frame_size = Vector2i(data.decode_u32(0), data.decode_u32(4))
        stride = data.decode_u32(8)
        channel_order = data.decode_u32(12)
        if frame_size.x < 1 or frame_size.y < 1 or frame_size.x > 8192 or frame_size.y > 8192 or stride < frame_size.x * 4 or stride > frame_size.x * 4 + 255 or stride % 4 != 0 or channel_order > 1:
            set_process(false)
            failed.emit("Invalid embedded Unity frame.")
            return
        # The player sends a header only once its GPU copy is complete.
        # Only a new header replenishes one request, even on a partial read.
        _request_frame()
    var length := stride * frame_size.y
    # Leave time for texture upload and input in a 60 Hz tick. A 15 MB
    # Retina frame can take about 11 ms to drain even on loopback.
    var until := Time.get_ticks_usec() + (11000 if length > 8 * 1024 * 1024 else 4000)
    while pixels.size() < length:
        var available := mini(peer.get_available_bytes(), length - pixels.size())
        if available <= 0:
            return
        var part := peer.get_partial_data(available)
        if part[0] != OK or part[1].is_empty():
            return
        if pixels.is_empty():
            pixels = part[1]
        else:
            pixels.append_array(part[1])
        if pixels.size() < length and Time.get_ticks_usec() >= until:
            return
    if _startup_until:
        _check_startup_frame(Time.get_ticks_msec())
    var frame := Image.create_from_data(stride >> 2, frame_size.y, false, Image.FORMAT_RGBA8, pixels)
    var first := image_texture == null
    if first or Vector2i(image_texture.get_size()) != frame.get_size():
        image_texture = ImageTexture.create_from_image(frame)
        frame_region.atlas = image_texture
    else:
        image_texture.update(frame)
    if frame_region.region.size != Vector2(frame_size):
        frame_region.region = Rect2(Vector2.ZERO, Vector2(frame_size))
    if first:
        texture = frame_region
    var bgra := channel_order == 1
    if first or material.get_shader_parameter("bgra") != bgra:
        material.set_shader_parameter("bgra", bgra)
    stride = 0
    pixels = PackedByteArray()
    if first:
        first_frame.emit()

func watch_startup(now: int = Time.get_ticks_msec()) -> void:
    _previous_frame_at = now
    # The first scene can spend seconds in a single coroutine before the
    # next drawable. Count presented frames as well as bounding wall time.
    _startup_frames = 24
    _startup_until = now + 60000

# SceneLoaded can precede the coroutine that builds the first menu. Look
# only for sustained, slow clear frames during startup. Keep requesting
# frames throughout and release the indicator on the first drawn pixel.
func _check_startup_frame(now: int) -> void:
    var slow := now - _previous_frame_at >= 100
    _previous_frame_at = now
    _startup_frames -= 1
    if now >= _startup_until or (_startup_frames < 0 and not _startup_wait):
        _startup_until = 0
    elif (_startup_wait or slow) and _is_white_frame():
        if _white_since < 0:
            _white_since = now
        elif not _startup_wait and now - _white_since >= 500:
            _startup_wait = true
            startup_wait_changed.emit(true)
        return
    _white_since = -1
    if _startup_wait:
        _startup_wait = false
        _startup_until = 0
        startup_wait_changed.emit(false)

func _is_white_frame() -> bool:
    var row := frame_size.x * 4
    var middle := (frame_size.y >> 1) * stride + (frame_size.x >> 1) * 4
    if pixels.decode_u32(0) != 0xffffffff or pixels.decode_u32(middle) != 0xffffffff:
        return false
    if row == stride:
        return pixels.count(255) == pixels.size()
    # Metal aligns rows to 256 bytes. Padding is outside the visible image.
    for offset in range(0, pixels.size(), stride):
        if pixels.slice(offset, offset + row).count(255) != row:
            return false
    return true

func _request_frame(prefetch: bool = false) -> void:
    var viewport_pixels := get_viewport().get_texture().get_size()
    _event(REQUEST_FRAME, int(prefetch), 0, viewport_pixels)

func _notification(what: int) -> void:
    if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
        _release_input()
    elif what == NOTIFICATION_APPLICATION_FOCUS_IN and has_focus():
        _focus_game()

func _focus_game() -> void:
    if authenticated and not input_focused:
        input_focused = true
        _event(FOCUS, 1)

func _event(kind: int, flags: int = 0, code: int = 0, point: Vector2 = Vector2.ZERO, delta: Vector2 = Vector2.ZERO, character: int = 0) -> void:
    if not authenticated or peer == null or peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
        return
    var data := PackedByteArray()
    data.resize(32)
    data.encode_u32(0, kind)
    data.encode_u32(4, flags)
    data.encode_u32(8, code)
    data.encode_float(12, point.x)
    data.encode_float(16, point.y)
    data.encode_float(20, delta.x)
    data.encode_float(24, delta.y)
    data.encode_u32(28, character)
    peer.put_data(data)

func _flags(event: InputEventWithModifiers) -> int:
    return int(event.shift_pressed) * 2 + int(event.ctrl_pressed) * 4 + int(event.alt_pressed) * 8 + int(event.meta_pressed) * 16

func _gui_input(event: InputEvent) -> void:
    if image_texture == null:
        return
    if event is InputEventKey:
        if event.meta_pressed and event.keycode == KEY_W:
            if event.pressed and not event.echo:
                exit_requested.emit()
            accept_event()
            return
        var key: int = event.physical_keycode if event.physical_keycode else event.keycode
        if event.pressed:
            _focus_game()
            pressed_keys[key] = true
        else:
            pressed_keys.erase(key)
        _event(KEY, _flags(event) + int(event.pressed) + 32 * int(event.echo), key, Vector2.ZERO, Vector2.ZERO, event.unicode)
        accept_event()
        return
    if not event is InputEventMouse:
        return
    var extent := Vector2(frame_size) * minf(size.x / frame_size.x, size.y / frame_size.y)
    var local: Vector2 = (event.position - (size - extent) * 0.5) / extent
    if pressed_buttons.is_empty() and not Rect2(Vector2.ZERO, Vector2.ONE).has_point(local):
        return
    local = local.clamp(Vector2.ZERO, Vector2.ONE)
    if event is InputEventMouseMotion:
        _event(POINTER_MOVE, _flags(event), 0, local, event.relative / extent)
    elif event is InputEventMouseButton:
        var button: int = event.button_index
        if button >= MOUSE_BUTTON_WHEEL_UP and button <= MOUSE_BUTTON_WHEEL_RIGHT:
            if event.pressed:
                var wheel := Vector2(int(button == MOUSE_BUTTON_WHEEL_RIGHT) - int(button == MOUSE_BUTTON_WHEEL_LEFT), int(button == MOUSE_BUTTON_WHEEL_UP) - int(button == MOUSE_BUTTON_WHEEL_DOWN))
                _event(SCROLL, _flags(event), 0, local, wheel * event.factor)
        elif button in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE]:
            if event.pressed:
                grab_focus()
                _focus_game()
                pressed_buttons[button] = local
            else:
                pressed_buttons.erase(button)
            _event(POINTER_BUTTON, _flags(event) + int(event.pressed) + 32 * int(event.double_click), button, local)
    accept_event()

func _release_input() -> void:
    for key in pressed_keys:
        _event(KEY, 0, key)
    for button in pressed_buttons:
        _event(POINTER_BUTTON, 0, button, pressed_buttons[button])
    pressed_keys.clear()
    pressed_buttons.clear()
    input_focused = false
    _event(FOCUS)

func close() -> void:
    set_process(false)
    _release_input()
    if peer != null:
        peer.disconnect_from_host()
        peer = null
    authenticated = false
    server.stop()
    if not endpoint.is_empty():
        DirAccess.remove_absolute(endpoint)
        endpoint = ""

func _exit_tree() -> void:
    close()
