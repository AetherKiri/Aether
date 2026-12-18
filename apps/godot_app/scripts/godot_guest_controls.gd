extends "res://scripts/game_virtual_controls.gd"

# The guest owns the root Window and pauses the library scene. Its input map
# needs real Godot events (including physical keys), not EngineApi key codes.
const KEYS := {
    0x08: KEY_BACKSPACE, 0x09: KEY_TAB, 0x0D: KEY_ENTER,
    VK_SHIFT: KEY_SHIFT, VK_CONTROL: KEY_CTRL, VK_ALT: KEY_ALT, 0x1B: KEY_ESCAPE,
    0x21: KEY_PAGEUP, 0x22: KEY_PAGEDOWN, 0x23: KEY_END, 0x24: KEY_HOME,
    0x25: KEY_LEFT, 0x26: KEY_UP, 0x27: KEY_RIGHT, 0x28: KEY_DOWN,
    0x2D: KEY_INSERT, 0x2E: KEY_DELETE,
}
const RETURN_BUTTON_HEIGHT := 48.0

var _playing := false
var _saved_emulation := false
var _mouse_from_touch := false
var _contact := -1
var _last_point := Vector2.ZERO
var _buttons := 0
var _gui_contacts := {}

func prepare(host, profiles: Dictionary) -> void:
    process_mode = Node.PROCESS_MODE_ALWAYS
    setup(host.ui_tokens)
    layer = OVERLAY_LAYER + 1
    # Leave room for the game's own top-right toolbar.
    _menu_y_ratio = 0.33
    layout_profile_changed.connect(_pass_mouse_through_caps)
    set_layout_profiles(profiles)
    set_input_mode(host.game_virtual_input_mode)
    set_menu_button_enabled(host.game_virtual_menu_enabled)
    set_keyboard_controls_opacity(host.game_virtual_keyboard_opacity)
    key_event_requested.connect(_send_key)
    pointer_move_requested.connect(_motion)
    pointer_button_requested.connect(_button)
    pointer_scroll_requested.connect(_wheel)
    virtual_controls_requested.connect(_position_pointer)
    input_mode_changed.connect(func(_mode): _position_pointer())
    keyboard_requested.connect(func():
        if DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
            DisplayServer.virtual_keyboard_show("")
    )

func _pass_mouse_through_caps() -> void:
    # routes_pointer owns cap touches. The virtual mouse must still be able
    # to click game UI underneath a translucent key.
    for cap: Button in _caps.values():
        cap.mouse_filter = Control.MOUSE_FILTER_IGNORE

func _position_pointer() -> void:
    if is_panel_open() and not is_touch_mode():
        _motion(cursor_screen_position(), Vector2.ZERO)

func start() -> void:
    _playing = true
    if OS.get_name() == "Android":
        # Guest window setup can bring the status bar back over the return
        # button. The library restores system bars on leaving game mode.
        get_window().mode = Window.MODE_FULLSCREEN
    _saved_emulation = Input.emulate_mouse_from_touch
    _mouse_from_touch = _saved_emulation and ProjectSettings.get_setting_with_override(
        "input_devices/pointing/emulate_mouse_from_touch")
    # Godot sends the emulated mouse press before ScreenTouch. A button that
    # hides on press can expose a second button to the same finger. Route the
    # contact once, after the pad has had a chance to claim it.
    Input.emulate_mouse_from_touch = false
    get_viewport().size_changed.connect(_layout_guest)
    _layout_guest()
    set_enabled(true)

func stop() -> void:
    if not _playing:
        return
    _release_contacts()
    set_enabled(false)
    get_viewport().size_changed.disconnect(_layout_guest)
    Input.emulate_mouse_from_touch = _saved_emulation
    _playing = false

func _exit_tree() -> void:
    stop()

func _notification(what: int) -> void:
    if _playing and what in [NOTIFICATION_APPLICATION_FOCUS_OUT, NOTIFICATION_APPLICATION_PAUSED]:
        _release_contacts()

func _release_contacts() -> void:
    release_all()
    _reset_cursor_touch_gesture()
    _mouse_mode_blocked_touch_indices.clear()
    _menu_touch_index = -1
    _gui_contacts.clear()
    if _contact >= 0:
        _button(false, 0, 0, _last_point, true)
        _contact = -1

func _layout_guest() -> void:
    var viewport := get_viewport()
    var bounds := viewport.get_visible_rect()
    var safe := viewport.get_screen_transform().affine_inverse() * Rect2(DisplayServer.get_display_safe_area())
    safe = bounds.intersection(safe)
    if not safe.has_area():
        safe = bounds
    # Keep Esc clear of the player's return button in the upper left.
    if safe.position.y < RETURN_BUTTON_HEIGHT and safe.size.y > 2 * RETURN_BUTTON_HEIGHT:
        safe = safe.grow_side(SIDE_TOP, safe.position.y - RETURN_BUTTON_HEIGHT)
    # The first layout can still have the library's portrait dimensions.
    if not is_panel_open() and not _safe_rect.is_equal_approx(safe):
        _cursor_initialized = false
    layout(bounds.size, safe)

func _clamp_cursor() -> void:
    # The pad avoids system insets and the return button, but the guest can
    # place clickable objects anywhere in its viewport.
    var bounds := get_viewport().get_visible_rect()
    cursor_handle.position = cursor_screen_position().clamp(bounds.position, bounds.end - Vector2.ONE) - CURSOR_HOTSPOT

func _input(event: InputEvent) -> void:
    if not _playing or event.device == INPUT_DEVICE_ID_EMULATION:
        return
    if not (event is InputEventScreenTouch or event is InputEventScreenDrag):
        return
    var touch := event as InputEventScreenTouch
    var point: Vector2 = event.position
    var index: int = event.index
    if index != _contact:
        if touch and touch.pressed and _system_control_at(point):
            _gui_contacts[index] = true
        if _gui_contacts.has(index):
            # Menu / selector Buttons handle native touches, including releases
            # outside their rect. The edge handle also tracks vertical drags.
            var on_handle := menu_button.get_global_rect().has_point(point)
            if index == _menu_touch_index or (touch and touch.pressed and on_handle):
                routes_pointer(event)
            if touch and not touch.pressed:
                _gui_contacts.erase(index)
            return
        if routes_pointer(event):
            get_viewport().set_input_as_handled()
            return
        if not _mouse_from_touch or _contact >= 0 or not touch or not touch.pressed:
            return
        _contact = index
    get_viewport().set_input_as_handled()
    if touch:
        _button(touch.pressed, 0, 0, point, touch.canceled, touch.double_tap)
        if not touch.pressed:
            _contact = -1
    else:
        _motion(point, point - _last_point)
    _last_point = point

func _send_key(pressed: bool, code: int, modifiers: int) -> void:
    var key := InputEventKey.new()
    key.keycode = KEY_F1 + code - 0x70 if code >= 0x70 and code <= 0x7B else KEYS.get(code, code)
    key.physical_keycode = key.keycode
    key.shift_pressed = (modifiers & 1) != 0
    key.alt_pressed = (modifiers & 2) != 0
    key.ctrl_pressed = (modifiers & 4) != 0
    key.pressed = pressed
    if pressed and not (key.alt_pressed or key.ctrl_pressed):
        if code >= KEY_A and code <= KEY_Z:
            key.unicode = code if key.shift_pressed else code + 32
        elif code == KEY_SPACE or (code >= KEY_0 and code <= KEY_9):
            key.unicode = code
    Input.parse_input_event(key)

func _motion(point: Vector2, delta: Vector2) -> void:
    var motion := InputEventMouseMotion.new()
    motion.relative = get_viewport().get_screen_transform().basis_xform(delta)
    motion.screen_relative = motion.relative
    _send_mouse(motion, point)

func _button(pressed: bool, button: int, _modifiers: int, point: Vector2, canceled := false, double_click := false) -> void:
    var event := InputEventMouseButton.new()
    event.button_index = MOUSE_BUTTON_RIGHT if button == 1 else MOUSE_BUTTON_LEFT
    event.pressed = pressed
    event.canceled = canceled
    event.double_click = double_click
    var mask := 1 << button
    _buttons = _buttons | mask if pressed else _buttons & ~mask
    _send_mouse(event, point)

func _wheel(delta: float, point: Vector2) -> void:
    for pressed in [true, false]:
        var event := InputEventMouseButton.new()
        event.button_index = MOUSE_BUTTON_WHEEL_UP if delta > 0 else MOUSE_BUTTON_WHEEL_DOWN
        event.factor = absf(delta)
        event.pressed = pressed
        _send_mouse(event, point)

func _send_mouse(event: InputEventMouse, point: Vector2) -> void:
    # Input.parse_input_event starts in window pixels, including letterboxing.
    event.position = get_viewport().get_screen_transform() * point
    event.global_position = event.position
    event.button_mask = _buttons
    Input.parse_input_event(event)
