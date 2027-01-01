extends CanvasLayer

signal key_event_requested(pressed: bool, key_code: int, modifiers: int)
signal pointer_move_requested(screen_position: Vector2, screen_delta: Vector2)
signal pointer_button_requested(
    pressed: bool,
    button: int,
    modifiers: int,
    screen_position: Vector2
)
signal pointer_scroll_requested(delta_y: float, screen_position: Vector2)
signal keyboard_requested
signal virtual_controls_requested
signal modifier_requested
signal input_mode_changed(mode: String)
signal menu_open_changed(open: bool)
signal layout_profile_changed

const Layouts := preload("res://scripts/virtual_button_layout.gd")
const VK_SHIFT := 0x10
const VK_CONTROL := 0x11
const VK_ALT := 0x12
const VK_A := 0x41
const VK_D := 0x44
const VK_S := 0x53
const VK_W := 0x57
const WASD_ARROWS := {VK_W: 0x26, VK_A: 0x25, VK_S: 0x28, VK_D: 0x27}
const POINTER_MOD_RIGHT := 0x10
const OVERLAY_LAYER := 120
const BUTTON_MIN_SIZE := 44.0
const BUTTON_MAX_SIZE := 68.0
const MENU_BUTTON_SIZE := Vector2(44.0, 40.0)
const CURSOR_SIZE := 44.0
const CURSOR_HOTSPOT := Vector2(15.0, 10.0)
const CURSOR_TAP_DRAG_THRESHOLD := 10.0
const CURSOR_TWO_FINGER_TAP_WINDOW_MSEC := 220
const MENU_DRAG_THRESHOLD := 6.0
const SCROLL_HOLD_DELAY_MSEC := 360
const SCROLL_HOLD_REPEAT_MSEC := 90
const SCROLL_HOLD_MAX_CATCH_UP_STEPS := 4
const DPAD_DEAD_ZONE_RATIO := 0.18
const DPAD_DIRECTION_AXIS_THRESHOLD := 0.382683
const INPUT_DEVICE_ID_EMULATION := -1
const INPUT_MODE_MOUSE := "mouse"
const INPUT_MODE_TOUCH := "touch"
const INPUT_MODE_MOUSE_ONLY := "mouse_only"
const INPUT_MODES := [INPUT_MODE_MOUSE, INPUT_MODE_TOUCH, INPUT_MODE_MOUSE_ONLY]
const SELECTOR_HIDE_DELAY_MSEC := 3000
const SELECTOR_GAP := 8.0
const SELECTOR_MAX_WIDTH := 120.0
const SELECTOR_FONT := preload("res://assets/fonts/aetherkiri-runtime-cjk.otf")
const KEYBOARD_CONTROLS_OPACITY_MIN := 0.2
const KEYBOARD_CONTROLS_OPACITY_MAX := 1.0

const REFERENCE_FILL := Color(0.30, 0.31, 0.33, 0.58)
const REFERENCE_FILL_HOVER := Color(0.36, 0.37, 0.39, 0.72)
const REFERENCE_BORDER := Color(0.82, 0.84, 0.88, 0.72)
const REFERENCE_TEXT := Color(0.94, 0.95, 0.97, 0.84)
const COMPUTER_USE_CURSOR_FILL := Color(0.08, 0.12, 0.15, 0.82)
const COMPUTER_USE_CURSOR_OUTLINE := Color(0.68, 0.78, 0.84, 0.96)

var menu_button: Button
var keyboard_button: Button
var dismiss_keyboard_button: Button
var virtual_controls_button: Button
var modifier_button: Button
var _modifier_available := false
var input_mode_button: Button
var profile_button: Button
var escape_button: Button
var control_button: Button
var w_button: Button
var a_button: Button
var s_button: Button
var d_button: Button
var digit_buttons: Array[Button] = []
var enter_button: Button
var space_button: Button
var mouse_left_button: Button
var mouse_right_button: Button
var scroll_up_button: Button
var scroll_down_button: Button
var cursor_handle: Control
var dpad_backdrop: Panel
var dpad_center: Panel

var _profiles: Array = []
var _profile_index := 0
var _profile: Dictionary
var _caps := {} # Stable layout id -> Button (including fixed Mouse slots).
var _active_caps := {}
var _cap_pointers := {}
var _arrows := false
var cap_input_handled := false
const MOUSE_CONTACT := -2

var _layout_preview := false
var _root: Control
var _tokens
var _enabled := false
var _menu_button_enabled := true
var _keyboard_controls_opacity := 1.0
var _panel_open := false
var _menu_open := false
var _menu_visible := false
var _safe_rect := Rect2()
var _window_size := Vector2.ZERO
var _cursor_extent := Vector2.ZERO
var _cursor_facing := Vector2.ONE
var _held_keys := {}
var _held_mouse_buttons := {}
var _panel_controls: Array[Control] = []
var _interactive_controls: Array[Control] = []
var _cursor_touch_index := -1
var _cursor_mouse_dragging := false
var _cursor_initialized := false
var _cursor_drag_has_position := false
var _cursor_drag_last_screen_position := Vector2.ZERO
var _cursor_touch_start_screen_position := Vector2.ZERO
var _cursor_touch_down_msec := 0
var _cursor_touch_tap_candidate := false
var _cursor_touch_released := false
var _cursor_secondary_touch_index := -1
var _cursor_secondary_touch_start_screen_position := Vector2.ZERO
var _cursor_secondary_touch_released := false
var _cursor_two_finger_tap_candidate := false
var _menu_touch_index := -1
var _menu_mouse_dragging := false
var _menu_drag_start_pointer_y := 0.0
var _menu_drag_grab_offset_y := 0.0
var _menu_drag_moved := false
var _menu_y_ratio := 0.0
var _input_mode := INPUT_MODE_MOUSE
var _selector_hide_at_msec := 0
var _mouse_mode_blocked_touch_indices := {}
var _held_scroll_direction := 0.0
var _scroll_next_repeat_msec := 0
var _dpad_touch_index := -1
var _dpad_mouse_dragging := false
var _dpad_home_position := Vector2.ZERO
var _dpad_travel_radius := 0.0
var _dpad_vector := Vector2.ZERO
var _dpad_held_keys := {}

func setup(tokens, preview_parent: Control = null) -> void:
    if _root != null:
        return
    name = "GameVirtualControls"
    layer = OVERLAY_LAYER
    _tokens = tokens

    _root = Control.new()
    _root.name = "Root"
    _root.set_anchors_preset(Control.PRESET_FULL_RECT)
    _root.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _layout_preview = preview_parent != null
    if _layout_preview:
        # Render the actual game controls below the editor's input surface.
        _root.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_DISABLED
        _root.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
        preview_parent.add_child(_root)
    else:
        add_child(_root)

    menu_button = _create_action_button("MenuButton", "Menu")
    keyboard_button = _create_action_button("KeyboardButton", "Keyboard")
    virtual_controls_button = _create_action_button(
        "VirtualControlsButton", "Control Pad"
    )
    virtual_controls_button.tooltip_text = "Show controls, layout and input mode"
    modifier_button = _create_action_button("ModifierButton", "Modifier")
    modifier_button.add_theme_font_override("font", SELECTOR_FONT)
    modifier_button.pressed.connect(_request_modifier)
    menu_button.pressed.connect(_toggle_menu)
    keyboard_button.pressed.connect(_request_keyboard)
    virtual_controls_button.pressed.connect(show_virtual_controls)
    _root.add_child(menu_button)
    _root.add_child(keyboard_button)
    dismiss_keyboard_button = _create_action_button("DismissKeyboard", "")
    dismiss_keyboard_button.hide()
    _root.add_child(dismiss_keyboard_button)
    _apply_menu_option_style(dismiss_keyboard_button)
    _root.add_child(virtual_controls_button)
    _root.add_child(modifier_button)

    _apply_edge_menu_style(menu_button)
    _attach_edge_menu_icon(menu_button)
    _apply_menu_option_style(keyboard_button)
    _apply_menu_option_style(virtual_controls_button)
    _apply_menu_option_style(modifier_button)

    profile_button = _create_pad_selector("ProfileButton", _cycle_profile)
    input_mode_button = _create_pad_selector("InputModeButton", _toggle_input_mode)
    _sync_input_mode_presentation()

    dpad_backdrop = _create_decorative_panel(
        "DpadBackdrop",
        _button_style(Color(0.31, 0.32, 0.34, 0.46), REFERENCE_BORDER, true)
    )
    dpad_backdrop.z_index = -2
    _root.add_child(dpad_backdrop)
    _panel_controls.append(dpad_backdrop)

    dpad_center = _create_decorative_panel(
        "DpadCenter",
        _button_style(Color(0.42, 0.43, 0.45, 0.46), REFERENCE_BORDER, true)
    )
    dpad_center.z_index = -1
    _root.add_child(dpad_center)
    _panel_controls.append(dpad_center)

    escape_button = _add_cap("Esc", "EscapeButton")
    control_button = _add_cap("Ctrl", "ControlButton")
    w_button = _add_key_button("WButton", "W", VK_W)
    a_button = _add_key_button("AButton", "A", VK_A)
    s_button = _add_key_button("SButton", "S", VK_S)
    d_button = _add_key_button("DButton", "D", VK_D)
    for direction_button in [w_button, a_button, s_button, d_button]:
        _apply_dpad_button_style(direction_button)
        # The whole disc is an eight-way joystick. Direction labels are only
        # visual targets; letting their individual Buttons handle input would
        # prevent a drag from holding two keys on a diagonal.
        direction_button.toggle_mode = true
        direction_button.set_pressed_no_signal(false)
        direction_button.mouse_filter = Control.MOUSE_FILTER_IGNORE
        _interactive_controls.erase(direction_button)
    for number in range(1, 5):
        digit_buttons.append(_add_cap(str(number), "Digit%dButton" % number))
    enter_button = _add_cap("Enter", "EnterButton")
    space_button = _add_cap("Space", "SpaceButton")
    mouse_left_button = _add_cap("mouse_left", "MouseLeftButton")
    mouse_right_button = _add_cap("mouse_right", "MouseRightButton")
    scroll_up_button = _add_cap("wheel_up", "ScrollUpButton")
    scroll_down_button = _add_cap("wheel_down", "ScrollDownButton")

    cursor_handle = Control.new()
    cursor_handle.name = "MouseCursor"
    cursor_handle.mouse_filter = Control.MOUSE_FILTER_IGNORE
    _attach_pointer_visual(cursor_handle)
    _root.add_child(cursor_handle)
    _panel_controls.append(cursor_handle)

    _interactive_controls.append(menu_button)
    _interactive_controls.append(keyboard_button)
    _interactive_controls.append(dismiss_keyboard_button)
    _interactive_controls.append(virtual_controls_button)
    _interactive_controls.append(modifier_button)
    set_layout_profiles(Layouts.empty_book(false))
    set_enabled(false)

func set_modifier_available(available: bool, caption: String = "Modifier") -> void:
    if modifier_button == null:
        return
    if _modifier_available == available and modifier_button.text == caption:
        return
    _modifier_available = available
    modifier_button.text = caption
    modifier_button.accessibility_name = caption
    if _safe_rect.has_area():
        layout(_window_size, _safe_rect)
    _sync_visibility()

func _sync_overlay_visibility() -> void:
    visible = _enabled and (_menu_button_enabled or dismiss_keyboard_button.visible)

# This is a keyboard action, available even if the user hid the edge menu.
func set_keyboard_top(top: float) -> void:
    if top < 0.0:
        if dismiss_keyboard_button.visible:
            dismiss_keyboard_button.hide()
            _sync_overlay_visibility()
        return
    var button := dismiss_keyboard_button
    button.size = Vector2(maxf(108.0, button.get_combined_minimum_size().x + 24.0), 44.0)
    button.position = Vector2(
        maxf(_safe_rect.position.x, _safe_rect.end.x - button.size.x - 8.0),
        maxf(_safe_rect.position.y, minf(top, _safe_rect.end.y) - button.size.y - 6.0)
    )
    if not button.visible:
        button.show()
        _sync_overlay_visibility()

func set_enabled(enabled: bool) -> void:
    if _enabled == enabled:
        _sync_overlay_visibility()
        return
    _enabled = enabled
    if not enabled:
        cancel_input()
        _panel_open = false
        _menu_open = false
    _sync_overlay_visibility()
    _sync_visibility()

func cancel_input() -> void:
    release_all()
    _reset_cursor_touch_gesture()
    _cursor_mouse_dragging = false
    _reset_cursor_drag_position()
    _menu_touch_index = -1
    _menu_mouse_dragging = false
    _menu_drag_moved = false
    _dpad_touch_index = -1
    _dpad_mouse_dragging = false
    _mouse_mode_blocked_touch_indices.clear()

func set_menu_button_enabled(enabled: bool) -> void:
    if _menu_button_enabled == enabled:
        _sync_overlay_visibility()
        return
    _menu_button_enabled = enabled
    if not enabled:
        cancel_input()
        _panel_open = false
        _menu_open = false
    _sync_overlay_visibility()
    _sync_visibility()

func is_menu_button_enabled() -> bool:
    return _menu_button_enabled

func set_keyboard_controls_opacity(opacity: float) -> void:
    var value := clampf(
        opacity,
        KEYBOARD_CONTROLS_OPACITY_MIN,
        KEYBOARD_CONTROLS_OPACITY_MAX
    )
    if _keyboard_controls_opacity == value:
        return
    _keyboard_controls_opacity = value
    _apply_keyboard_controls_opacity()

func keyboard_controls_opacity() -> float:
    return _keyboard_controls_opacity

func is_panel_open() -> bool:
    return _panel_open

func is_menu_open() -> bool:
    return _menu_open

func input_mode() -> String:
    return _input_mode

func is_touch_mode() -> bool:
    return _input_mode == INPUT_MODE_TOUCH

func set_input_mode(mode: String, notify: bool = false) -> void:
    var normalized := mode if mode in INPUT_MODES else INPUT_MODE_MOUSE
    if _input_mode == normalized:
        _sync_input_mode_presentation()
        _sync_visibility()
        return
    release_all()
    _reset_cursor_touch_gesture()
    _cursor_mouse_dragging = false
    _reset_cursor_drag_position()
    _mouse_mode_blocked_touch_indices.clear()
    _input_mode = normalized
    _sync_input_mode_presentation()
    _show_pad_selectors()
    _sync_visibility()
    if notify:
        input_mode_changed.emit(_input_mode)

func show_virtual_controls() -> void:
    if not _enabled or not _menu_button_enabled:
        return
    _menu_open = false
    _panel_open = true
    _show_pad_selectors()
    _sync_visibility()
    virtual_controls_requested.emit()

func release_all() -> void:
    _cap_pointers.clear()
    for cap in _active_caps.keys():
        _cap_up(cap)
    _cancel_scroll_hold()
    _dpad_touch_index = -1
    _dpad_mouse_dragging = false
    _reset_dpad()
    for key_variant in _held_keys.keys():
        _held_keys.erase(key_variant)
        key_event_requested.emit(false, int(key_variant), _key_modifiers())
    for mouse_variant in _held_mouse_buttons.keys().duplicate():
        var state: Dictionary = _held_mouse_buttons[mouse_variant]
        _release_mouse_button(
            int(state.get("button", 0)),
            int(state.get("modifiers", 0))
        )

func layout(window_size: Vector2, safe_rect: Rect2, preview_geometry: Dictionary = {}) -> void:
    if _root == null:
        return
    _window_size = window_size
    _safe_rect = safe_rect
    var short_edge := minf(safe_rect.size.x, safe_rect.size.y)
    var diameter := clampf(short_edge * 0.13, BUTTON_MIN_SIZE, BUTTON_MAX_SIZE)
    var gap := clampf(diameter * 0.13, 6.0, 9.0)
    var margin := clampf(diameter * 0.2, 9.0, 14.0)
    var safe_end := safe_rect.end

    # Keep the edge affordance close to the 40 px standard-button token from
    # DESIGN.md instead of scaling it up with the larger virtual key caps.
    var menu_size := MENU_BUTTON_SIZE
    var menu_y_range := maxf(0.0, safe_rect.size.y - menu_size.y)
    menu_button.position = Vector2(
        safe_end.x - menu_size.x,
        safe_rect.position.y + menu_y_range * _menu_y_ratio
    )
    menu_button.size = menu_size
    _layout_edge_menu_icon()

    _layout_menu_options(diameter, gap)

    var homes := Layouts.mouse_geometry(safe_rect.size)
    # Reserve space for Esc and the first digit. On narrow screens shorten the
    # user-defined name first so the three input modes are still distinguishable.
    var left_limit: float = homes["Esc"].end.x + gap
    var right_limit: float = homes["1"].position.x - gap
    var row_width := clampf(
        right_limit - left_limit,
        2.0 * BUTTON_MIN_SIZE + SELECTOR_GAP,
        2.0 * SELECTOR_MAX_WIDTH + SELECTOR_GAP
    )
    var mode_width := minf(SELECTOR_MAX_WIDTH, row_width - SELECTOR_GAP - BUTTON_MIN_SIZE)
    var row_x := clampf((safe_rect.size.x - row_width) * 0.5, left_limit, maxf(left_limit, right_limit - row_width))
    profile_button.position = safe_rect.position + Vector2(row_x, margin)
    profile_button.size = Vector2(row_width - SELECTOR_GAP - mode_width, BUTTON_MIN_SIZE)
    input_mode_button.position = profile_button.position + Vector2(profile_button.size.x + SELECTOR_GAP, 0)
    input_mode_button.size = Vector2(mode_width, BUTTON_MIN_SIZE)

    var geometry := _profile if preview_geometry.is_empty() else preview_geometry
    for cap in geometry.buttons:
        var rect := Layouts.button_rect(cap, safe_rect.size, homes)
        rect.position += safe_rect.position
        if cap.id == "pad":
            _layout_dpad(rect, (homes.pad as Rect2).size.x)
        else:
            var button: Button = _caps[cap.id]
            button.position = rect.position
            button.size = rect.size
            var base_points := 14 if button.text.length() > 2 else 17
            button.add_theme_font_size_override("font_size", roundi(base_points * float(cap.get("scale", 1))))
            if cap.action in ["mouse_left", "mouse_right"]:
                _layout_mouse_icon(button)

    if not _cursor_initialized:
        cursor_handle.position = safe_rect.get_center() - CURSOR_HOTSPOT
        _cursor_initialized = true
    cursor_handle.size = Vector2.ONE * CURSOR_SIZE
    _clamp_cursor()

func _layout_dpad(pad_rect: Rect2, base_diameter: float) -> void:
    var dpad_origin := pad_rect.position
    var dpad_diameter := pad_rect.size.x
    dpad_backdrop.position = dpad_origin
    dpad_backdrop.size = Vector2.ONE * dpad_diameter

    var dpad_center_position := dpad_origin + Vector2.ONE * dpad_diameter * 0.5
    var direction_size := Vector2.ONE * dpad_diameter * 0.36
    var direction_offset := dpad_diameter * 0.30
    w_button.position = dpad_center_position + Vector2(0, -direction_offset) \
        - direction_size * 0.5
    a_button.position = dpad_center_position + Vector2(-direction_offset, 0) \
        - direction_size * 0.5
    s_button.position = dpad_center_position + Vector2(0, direction_offset) \
        - direction_size * 0.5
    d_button.position = dpad_center_position + Vector2(direction_offset, 0) \
        - direction_size * 0.5
    for button in [w_button, a_button, s_button, d_button]:
        button.size = direction_size
        button.add_theme_font_size_override("font_size", roundi(24.0 * dpad_diameter / base_diameter))

    var center_size := dpad_diameter * 0.34
    dpad_center.size = Vector2.ONE * center_size
    _dpad_home_position = (
        dpad_center_position - Vector2.ONE * center_size * 0.5
    )
    _dpad_travel_radius = (dpad_diameter - center_size) * 0.5
    _position_dpad_center()

func owns_viewport_pointer(event: InputEvent) -> bool:
    if not _enabled or not _panel_open or is_touch_mode():
        return false
    return (
        event is InputEventScreenTouch
        or event is InputEventScreenDrag
        or event is InputEventMouseButton
        or event is InputEventMouseMotion
    )

func routes_pointer(event: InputEvent) -> bool:
    cap_input_handled = false
    if not _enabled or _root == null:
        return false

    if _panel_open and _route_cap_pointer(event):
        cap_input_handled = true
        return true

    if event is InputEventScreenTouch:
        var touch := event as InputEventScreenTouch
        if touch.index == _dpad_touch_index:
            if touch.pressed:
                _update_dpad(touch.position)
            else:
                _dpad_touch_index = -1
                _reset_dpad()
            return true
        if (
            touch.pressed
            and _panel_open
            and _dpad_contains_point(touch.position)
        ):
            _cancel_cursor_tap_for_additional_touch(touch.index)
            if _dpad_touch_index == -1:
                _dpad_touch_index = touch.index
                # iOS may synthesize a mouse press before exposing the same
                # contact as ScreenTouch. The real touch owns the joystick.
                _dpad_mouse_dragging = false
                _update_dpad(touch.position)
            return true
        if _mouse_mode_blocked_touch_indices.has(touch.index):
            if not touch.pressed:
                _mouse_mode_blocked_touch_indices.erase(touch.index)
            return true
        if touch.index == _cursor_secondary_touch_index:
            if not touch.pressed:
                _finish_cursor_secondary_touch()
            return true
        if touch.pressed and _visible_interactive_control_at(touch.position):
            _cancel_cursor_tap_for_additional_touch(touch.index)
        if (
            touch.pressed
            and menu_button.visible
            and menu_button.get_global_rect().has_point(touch.position)
        ):
            _begin_menu_drag(touch.position.y)
            _menu_touch_index = touch.index
            return true
        if touch.index == _menu_touch_index:
            if not touch.pressed:
                _menu_touch_index = -1
                _finish_menu_drag()
            return true
        if (
            touch.pressed
            and _panel_open
            and not is_touch_mode()
            and not _visible_interactive_control_at(touch.position)
        ):
            if _cursor_touch_index == -1:
                if _cursor_two_finger_tap_candidate:
                    _cancel_cursor_two_finger_tap()
                    _mouse_mode_blocked_touch_indices[touch.index] = true
                    return true
                # iOS can deliver the same finger as both a mouse track and a
                # ScreenTouch track. Their positions are not guaranteed to be
                # in the same coordinate space, so the real touch must always
                # take ownership before its first ScreenDrag.
                if _cursor_mouse_dragging:
                    _cursor_mouse_dragging = false
                _begin_cursor_touch(touch.index, touch.position)
            elif _cursor_touch_index != touch.index:
                _begin_cursor_secondary_touch(touch.index, touch.position)
            return true
        if touch.index == _cursor_touch_index:
            if not touch.pressed:
                _finish_cursor_primary_touch()
            return true
    elif event is InputEventScreenDrag:
        var drag := event as InputEventScreenDrag
        if drag.index == _dpad_touch_index:
            _update_dpad(drag.position)
            return true
        if _mouse_mode_blocked_touch_indices.has(drag.index):
            return true
        if drag.index == _cursor_secondary_touch_index:
            _update_cursor_secondary_touch(drag.position)
            return true
        if drag.index == _menu_touch_index:
            _drag_menu_to(drag.position.y)
            return true
        if drag.index == _cursor_touch_index:
            _update_cursor_primary_touch(drag.position)
            return true
    elif event is InputEventMouseButton:
        var mouse_button := event as InputEventMouseButton
        if mouse_button.button_index == MOUSE_BUTTON_LEFT:
            if (
                mouse_button.pressed
                and _panel_open
                and _dpad_contains_point(mouse_button.position)
            ):
                if _dpad_touch_index == -1:
                    _dpad_mouse_dragging = true
                    _update_dpad(mouse_button.position)
                return true
            if _dpad_mouse_dragging:
                if not mouse_button.pressed:
                    _dpad_mouse_dragging = false
                    _reset_dpad()
                return true
            if (
                mouse_button.device != INPUT_DEVICE_ID_EMULATION
                and
                mouse_button.pressed
                and menu_button.visible
                and menu_button.get_global_rect().has_point(mouse_button.position)
            ):
                _begin_menu_drag(mouse_button.position.y)
                _menu_mouse_dragging = true
                return true
            if _menu_mouse_dragging:
                if not mouse_button.pressed:
                    _menu_mouse_dragging = false
                    _finish_menu_drag()
                return true
            if (
                mouse_button.pressed
                and _panel_open
                and not is_touch_mode()
                and not _visible_interactive_control_at(mouse_button.position)
            ):
                # Ignore a mouse press synthesized after the real touch. A
                # physical mouse remains supported because it has no active
                # ScreenTouch track.
                if _cursor_touch_index != -1:
                    return true
                _cursor_mouse_dragging = true
                _begin_cursor_drag(mouse_button.position)
                return true
            if _cursor_mouse_dragging:
                if not mouse_button.pressed:
                    _cursor_mouse_dragging = false
                    _finish_cursor_drag_if_inactive()
                return true
    elif event is InputEventMouseMotion:
        var motion := event as InputEventMouseMotion
        if _dpad_mouse_dragging:
            _update_dpad(motion.position)
            return true
        if (
            motion.device != INPUT_DEVICE_ID_EMULATION
            and _menu_mouse_dragging
        ):
            _drag_menu_to(motion.position.y)
            return true
        if _cursor_mouse_dragging:
            _drag_cursor_to(motion.position)
            return true

    if not _held_keys.is_empty() or not _held_mouse_buttons.is_empty():
        return event is InputEventScreenTouch \
            or event is InputEventScreenDrag \
            or event is InputEventMouseButton \
            or event is InputEventMouseMotion

    var position := _event_position(event)
    if position.x < 0.0 or position.y < 0.0:
        return false
    if _visible_interactive_control_at(position):
        return true
    if (
        _panel_open
        and not is_touch_mode()
        and cursor_handle.get_global_rect().has_point(position)
    ):
        return true
    if _panel_open and not is_touch_mode():
        return (
            event is InputEventScreenTouch
            or event is InputEventScreenDrag
            or event is InputEventMouseButton
            or event is InputEventMouseMotion
        )
    return false

# Native game surfaces use these regions to hand input to this same Control
# tree. Layout, gestures and actions remain owned by GameVirtualControls.
func pointer_regions() -> Array[Rect2]:
    var regions: Array[Rect2] = []
    if not _enabled or not _menu_button_enabled:
        return regions
    if _panel_open and not is_touch_mode():
        regions.append(_safe_rect)
        return regions
    for control in _interactive_controls:
        if control.visible:
            regions.append(control.get_global_rect())
    if dpad_backdrop.visible:
        regions.append(dpad_backdrop.get_global_rect())
    return regions

func hide_virtual_controls() -> void:
    release_all()
    _panel_open = false
    _menu_open = false
    _reset_cursor_touch_gesture()
    _cursor_mouse_dragging = false
    _reset_cursor_drag_position()
    _mouse_mode_blocked_touch_indices.clear()
    _sync_visibility()

func cursor_screen_position() -> Vector2:
    if cursor_handle == null:
        return Vector2.ZERO
    return cursor_handle.get_global_rect().position + CURSOR_HOTSPOT

func _add_key_button(
    node_name: String,
    label: String,
    key_code: int,
    wide: bool = false
) -> Button:
    var button := _create_control_button(node_name, label, wide)
    button.button_down.connect(func(): _press_key(_direction_code(key_code)))
    button.button_up.connect(func(): _release_key(_direction_code(key_code)))
    _root.add_child(button)
    _panel_controls.append(button)
    _interactive_controls.append(button)
    return button

func _add_cap(id: String, node_name: String) -> Button:
    var button := _create_control_button(node_name, "", true)
    # Track contacts ourselves so two fingers can hold different keys. The
    # GUI still blocks input behind the overlay but emits no duplicate click.
    button.button_mask = 0
    button.toggle_mode = true
    button.set_meta("cap_id", id)
    button.button_down.connect(_cap_down.bind(button))
    button.button_up.connect(_cap_up.bind(button))
    _root.add_child(button)
    _interactive_controls.append(button)
    _panel_controls.append(button)
    _caps[id] = button
    return button

func set_layout_profiles(book: Dictionary) -> void:
    _profiles = book.profiles if not book.profiles.is_empty() else [Layouts.first_profile()]
    _profile_index = 0
    for i in _profiles.size():
        if _profiles[i].id == book.active:
            _profile_index = i
            break
    _activate_profile(_profile_index)

func _cycle_profile() -> void:
    if not _enabled or not _panel_open:
        return
    if _profiles.size() > 1:
        _activate_profile((_profile_index + 1) % _profiles.size())
    _show_pad_selectors()

func _activate_profile(index: int) -> void:
    for contact in _cap_pointers:
        if contact >= 0:
            _mouse_mode_blocked_touch_indices[contact] = true
    if _dpad_touch_index >= 0:
        _mouse_mode_blocked_touch_indices[_dpad_touch_index] = true
    _profile_index = index
    set_layout_profile(_profiles[index])

func set_layout_profile(profile: Dictionary) -> void:
    release_all()
    _profile = profile.duplicate(true)
    profile_button.text = profile.name
    profile_button.accessibility_name = profile.name
    profile_button.tooltip_text = profile.name
    _arrows = profile.pad_mode == "arrows"
    var present := {}
    for cap in profile.buttons:
        if cap.id == "pad":
            continue
        present[cap.id] = true
        var button: Button = _caps.get(cap.id)
        if button == null:
            button = _add_cap(cap.id, "CustomButton")
        _configure_cap(button, cap.action)
    for id in _caps.keys():
        if present.has(id):
            continue
        var button: Button = _caps[id]
        button.set_meta("action", "")
        if id not in Layouts.CATALOG.data.mouse_buttons:
            _interactive_controls.erase(button)
            _panel_controls.erase(button)
            _caps.erase(id)
            _root.remove_child(button)
            button.queue_free()
    for system_control in [cursor_handle, profile_button, input_mode_button, menu_button, dismiss_keyboard_button, keyboard_button, virtual_controls_button, modifier_button]:
        system_control.move_to_front()
    _sync_direction_labels()
    _apply_keyboard_controls_opacity()
    _sync_visibility()
    if _safe_rect.has_area():
        layout(_window_size, _safe_rect)
    layout_profile_changed.emit()

func _configure_cap(button: Button, action: String) -> void:
    button.set_meta("action", action)
    button.accessibility_name = action
    button.tooltip_text = action
    button.text = Layouts.GLYPHS.get(action, action)
    button.clip_text = true
    button.add_theme_font_size_override("font_size", 14 if button.text.length() > 2 else 17)
    var mouse_icon := button.get_node_or_null("MouseIcon") as Control
    if action in ["mouse_left", "mouse_right"]:
        button.text = ""
        if mouse_icon == null:
            _attach_mouse_icon(button, action == "mouse_left")
        else:
            (mouse_icon as TextureRect).texture = Layouts.MOUSE_ICONS[action]
            mouse_icon.show()
    elif mouse_icon != null:
        mouse_icon.hide()
    if action in ["wheel_up", "wheel_down"]:
        button.set_meta("scroll_delta_y", 1.0 if action == "wheel_up" else -1.0)

func _system_control_at(point: Vector2) -> bool:
    for control in [menu_button, profile_button, input_mode_button, dismiss_keyboard_button, keyboard_button, virtual_controls_button, modifier_button]:
        if control.visible and control.get_global_rect().has_point(point):
            return true
    return false

func _cap_at(point: Vector2) -> Button:
    if _system_control_at(point):
        return null
    # Last drawn cap wins where the user deliberately overlaps buttons.
    for i in range(_interactive_controls.size() - 1, -1, -1):
        var cap := _interactive_controls[i] as Button
        if cap != null and cap.has_meta("cap_id") and cap.visible and cap.get_global_rect().has_point(point):
            return cap
    return null

func _route_cap_pointer(event: InputEvent) -> bool:
    var contact := MOUSE_CONTACT
    if event is InputEventScreenDrag:
        return _cap_pointers.has(event.index)
    if event is InputEventMouseMotion:
        return _cap_pointers.has(contact)
    if event is InputEventScreenTouch:
        contact = event.index
    elif not (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT):
        return false
    if event is InputEventMouseButton and event.device == INPUT_DEVICE_ID_EMULATION:
        if _cursor_mouse_dragging or _dpad_mouse_dragging or _menu_mouse_dragging:
            return false
        return _cap_at(event.position) != null
    if not event.pressed:
        var held: Button = _cap_pointers.get(contact)
        if held == null:
            return false
        _cap_pointers.erase(contact)
        if held not in _cap_pointers.values():
            _cap_up(held)
        return true
    if _cap_pointers.has(contact):
        return true
    var button := _cap_at(event.position)
    if button == null:
        return false
    if event is InputEventScreenTouch:
        _cancel_cursor_tap_for_additional_touch(contact)
        if _cap_pointers.get(MOUSE_CONTACT) == button:
            _cap_pointers.erase(MOUSE_CONTACT)
    _cap_pointers[contact] = button
    _cap_down(button)
    return true

func _cap_down(button: Button) -> void:
    if not _enabled or not _panel_open or not button.visible or _active_caps.has(button):
        return
    var action: String = button.get_meta("action")
    var already_held := action in _active_caps.values()
    _active_caps[button] = action
    button.set_pressed_no_signal(true)
    if not already_held:
        _send_cap_action(action, true)

func _cap_up(button: Button) -> void:
    if not _active_caps.has(button):
        return
    var action: String = _active_caps[button]
    _active_caps.erase(button)
    button.set_pressed_no_signal(false)
    if action not in _active_caps.values():
        _send_cap_action(action, false)

func _send_cap_action(action: String, down: bool) -> void:
    match action:
        "wheel_up", "wheel_down":
            var direction := 1.0 if action == "wheel_up" else -1.0
            if down: _press_scroll(direction)
            else: _release_scroll(direction)
        "mouse_left", "mouse_right":
            var index := 0 if action == "mouse_left" else 1
            var modifier := 0 if index == 0 else POINTER_MOD_RIGHT
            if down: _press_mouse_button(index, modifier)
            else: _release_mouse_button(index, modifier)
        _:
            var code := Layouts.key_code(action)
            if down: _press_key(code)
            else: _release_key(code)

func _create_control_button(node_name: String, label: String, wide: bool) -> Button:
    var button := Button.new()
    button.name = node_name
    button.text = label
    button.focus_mode = Control.FOCUS_NONE
    button.mouse_filter = Control.MOUSE_FILTER_STOP
    button.keep_pressed_outside = true
    button.add_theme_font_size_override("font_size", 14 if wide else 17)
    button.add_theme_color_override("font_color", REFERENCE_TEXT)
    button.add_theme_color_override("font_hover_color", Color.WHITE)
    button.add_theme_color_override("font_pressed_color", Color.WHITE)
    button.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.48))
    button.add_theme_constant_override("outline_size", 2)
    button.add_theme_stylebox_override(
        "normal",
        _button_style(REFERENCE_FILL, REFERENCE_BORDER, true)
    )
    button.add_theme_stylebox_override(
        "hover",
        _button_style(REFERENCE_FILL_HOVER, Color.WHITE, true)
    )
    button.add_theme_stylebox_override(
        "pressed",
        _button_style(
            Color(
                _tokens.accent.r,
                _tokens.accent.g,
                _tokens.accent.b,
                0.86
            ),
            Color.WHITE,
            true
        )
    )
    button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
    return button

func _create_action_button(node_name: String, label: String) -> Button:
    var button := _create_control_button(node_name, label, true)
    button.add_theme_font_size_override("font_size", 14)
    return button

func _create_decorative_panel(node_name: String, style: StyleBoxFlat) -> Panel:
    var panel := Panel.new()
    panel.name = node_name
    panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
    panel.add_theme_stylebox_override("panel", style)
    return panel

func _apply_dpad_button_style(button: Button) -> void:
    var empty := StyleBoxEmpty.new()
    button.add_theme_stylebox_override("normal", empty)
    button.add_theme_stylebox_override("hover", empty)
    button.add_theme_stylebox_override(
        "pressed",
        _button_style(
            Color(_tokens.accent.r, _tokens.accent.g, _tokens.accent.b, 0.48),
            Color.TRANSPARENT,
            true,
            0
        )
    )
    button.add_theme_font_size_override("font_size", 24)

func _dpad_contains_point(screen_position: Vector2) -> bool:
    if dpad_backdrop == null or not dpad_backdrop.is_visible_in_tree() or _system_control_at(screen_position):
        return false
    var backdrop_rect := dpad_backdrop.get_global_rect()
    return screen_position.distance_to(backdrop_rect.get_center()) \
        <= minf(backdrop_rect.size.x, backdrop_rect.size.y) * 0.5

func _update_dpad(screen_position: Vector2) -> void:
    if _dpad_travel_radius <= 0.0:
        return
    var offset := screen_position - dpad_backdrop.get_global_rect().get_center()
    if offset.length() > _dpad_travel_radius:
        offset = offset.normalized() * _dpad_travel_radius
    _dpad_vector = offset / _dpad_travel_radius
    _position_dpad_center()
    _set_dpad_keys(_dpad_vector)

func _position_dpad_center() -> void:
    if dpad_center == null:
        return
    dpad_center.position = (
        _dpad_home_position + _dpad_vector * _dpad_travel_radius
    )

func _set_dpad_keys(direction_vector: Vector2) -> void:
    var desired := {}
    if direction_vector.length() >= DPAD_DEAD_ZONE_RATIO:
        var direction := direction_vector.normalized()
        if direction.y <= -DPAD_DIRECTION_AXIS_THRESHOLD:
            desired[_direction_code(VK_W)] = true
        if direction.x <= -DPAD_DIRECTION_AXIS_THRESHOLD:
            desired[_direction_code(VK_A)] = true
        if direction.y >= DPAD_DIRECTION_AXIS_THRESHOLD:
            desired[_direction_code(VK_S)] = true
        if direction.x >= DPAD_DIRECTION_AXIS_THRESHOLD:
            desired[_direction_code(VK_D)] = true

    for key_variant in _dpad_held_keys.keys().duplicate():
        var key_code := int(key_variant)
        if not desired.has(key_code):
            _dpad_held_keys.erase(key_code)
            _release_key(key_code)
    for key_variant in desired.keys():
        var key_code := int(key_variant)
        if not _dpad_held_keys.has(key_code):
            _dpad_held_keys[key_code] = true
            _press_key(key_code)
    _sync_dpad_button_highlights(desired)

func _sync_dpad_button_highlights(desired: Dictionary) -> void:
    if w_button != null:
        w_button.set_pressed_no_signal(desired.has(_direction_code(VK_W)))
    if a_button != null:
        a_button.set_pressed_no_signal(desired.has(_direction_code(VK_A)))
    if s_button != null:
        s_button.set_pressed_no_signal(desired.has(_direction_code(VK_S)))
    if d_button != null:
        d_button.set_pressed_no_signal(desired.has(_direction_code(VK_D)))

func _direction_code(wasd: int) -> int:
    if not _arrows:
        return wasd
    return WASD_ARROWS[wasd]

func _sync_direction_labels() -> void:
    w_button.text = "↑" if _arrows else "W"
    a_button.text = "←" if _arrows else "A"
    s_button.text = "↓" if _arrows else "S"
    d_button.text = "→" if _arrows else "D"

func _reset_dpad() -> void:
    _set_dpad_keys(Vector2.ZERO)
    _dpad_vector = Vector2.ZERO
    _position_dpad_center()

func _apply_edge_menu_style(button: Button) -> void:
    button.text = ""
    button.tooltip_text = "Menu"
    button.add_theme_stylebox_override(
        "normal", _edge_menu_style(
            Color(0.10, 0.10, 0.11, 0.88),
            Color(0.82, 0.84, 0.88, 0.78)
        )
    )
    button.add_theme_stylebox_override(
        "hover", _edge_menu_style(
            Color(0.18, 0.19, 0.21, 0.96),
            Color(0.92, 0.93, 0.95, 0.94)
        )
    )
    button.add_theme_stylebox_override(
        "pressed", _edge_menu_style(
            Color(_tokens.accent.r, _tokens.accent.g, _tokens.accent.b, 0.82),
            Color(0.95, 0.97, 1.0, 0.98)
        )
    )

func _edge_menu_style(fill: Color, border: Color) -> StyleBoxFlat:
    var style := StyleBoxFlat.new()
    style.bg_color = fill
    style.border_color = border
    style.border_width_left = 2
    style.border_width_top = 2
    style.border_width_bottom = 2
    style.border_width_right = 0
    style.corner_radius_top_left = 999
    style.corner_radius_bottom_left = 999
    style.corner_radius_top_right = 0
    style.corner_radius_bottom_right = 0
    style.corner_detail = 16
    style.shadow_color = Color(0.0, 0.0, 0.0, 0.32)
    style.shadow_size = 3
    style.shadow_offset = Vector2(-2.0, 1.0)
    return style

func _attach_edge_menu_icon(button: Button) -> void:
    var icon := Control.new()
    icon.name = "MenuIcon"
    icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
    button.add_child(icon)

    for row in range(2):
        var track := Panel.new()
        track.name = "Track%d" % row
        track.mouse_filter = Control.MOUSE_FILTER_IGNORE
        var track_style := StyleBoxFlat.new()
        track_style.bg_color = Color(0.10, 0.10, 0.11, 0.72)
        track_style.border_color = Color(0.92, 0.93, 0.95, 0.94)
        track_style.set_border_width_all(2)
        track_style.set_corner_radius_all(999)
        track.add_theme_stylebox_override("panel", track_style)
        icon.add_child(track)

        var knob := Panel.new()
        knob.name = "Knob%d" % row
        knob.mouse_filter = Control.MOUSE_FILTER_IGNORE
        knob.add_theme_stylebox_override(
            "panel",
            _button_style(
                Color(0.92, 0.93, 0.95, 1.0),
                Color(0.10, 0.10, 0.11, 0.92),
                true,
                1
            )
        )
        icon.add_child(knob)

func _layout_edge_menu_icon() -> void:
    var icon := menu_button.get_node_or_null("MenuIcon") as Control
    if icon == null:
        return
    var icon_size := Vector2(
        minf(28.0, menu_button.size.x * 0.56),
        minf(30.0, menu_button.size.y * 0.62)
    )
    icon.position = (menu_button.size - icon_size) * 0.5
    icon.size = icon_size
    var track_height := maxf(8.0, icon_size.y * 0.28)
    var knob_size := track_height - 2.0
    for row in range(2):
        var track := icon.get_node("Track%d" % row) as Panel
        var knob := icon.get_node("Knob%d" % row) as Panel
        var row_y := 1.0 if row == 0 else icon_size.y - track_height - 1.0
        track.position = Vector2(0.0, row_y)
        track.size = Vector2(icon_size.x, track_height)
        knob.position = Vector2(
            icon_size.x - knob_size - 1.0 if row == 0 else 1.0,
            row_y + 1.0
        )
        knob.size = Vector2.ONE * knob_size

func _layout_menu_options(diameter: float, gap: float) -> void:
    var option_size := Vector2(maxf(108.0, diameter * 2.15), menu_button.size.y)
    var option_x := menu_button.position.x - option_size.x - gap
    var buttons: Array[Button] = [keyboard_button, virtual_controls_button]
    if _modifier_available:
        buttons.append(modifier_button)
    var options_height := option_size.y * buttons.size() + gap * (buttons.size() - 1)
    var options_top := clampf(
        menu_button.position.y,
        _safe_rect.position.y,
        _safe_rect.end.y - options_height
    )
    var option_y := options_top
    for button in buttons:
        button.position = Vector2(option_x, option_y)
        button.size = option_size
        option_y += option_size.y + gap

func _apply_menu_option_style(button: Button) -> void:
    button.add_theme_font_size_override("font_size", 13)
    button.add_theme_color_override("font_color", _tokens.text_primary)
    button.add_theme_color_override("font_hover_color", _tokens.text_primary)
    button.add_theme_color_override("font_pressed_color", _tokens.background)
    for state in ["normal", "hover", "pressed"]:
        var fill := Color(_tokens.background_raised.r, _tokens.background_raised.g, _tokens.background_raised.b, 0.94)
        if state == "hover":
            fill = _tokens.background_raised.lightened(0.08)
        elif state == "pressed":
            fill = _tokens.accent
        button.add_theme_stylebox_override(
            state,
            _button_style(fill, _tokens.separator, false, 10)
        )

func _create_pad_selector(node_name: String, action: Callable) -> Button:
    var button := _create_action_button(node_name, "")
    button.clip_text = true
    button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
    # The game's CanvasLayer does not inherit the launcher's CJK font fallback.
    button.add_theme_font_override("font", SELECTOR_FONT)
    button.add_theme_font_size_override("font_size", 13)
    button.pressed.connect(action)
    button.button_down.connect(_show_pad_selectors)
    button.button_up.connect(_show_pad_selectors)
    _root.add_child(button)
    _panel_controls.append(button)
    _interactive_controls.append(button)
    button.add_theme_stylebox_override(
        "normal",
        _button_style(Color(0.08, 0.10, 0.12, 0.88), REFERENCE_BORDER, false)
    )
    button.add_theme_stylebox_override(
        "hover",
        _button_style(Color(0.14, 0.18, 0.21, 0.94), Color.WHITE, false)
    )
    button.add_theme_stylebox_override(
        "pressed",
        _button_style(
            Color(_tokens.accent.r, _tokens.accent.g, _tokens.accent.b, 0.9),
            Color.WHITE,
            false
        )
    )
    return button

func _attach_mouse_icon(button: Button, highlights_left: bool) -> void:
    var icon := TextureRect.new()
    icon.name = "MouseIcon"
    icon.texture = Layouts.MOUSE_ICONS["mouse_left" if highlights_left else "mouse_right"]
    icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
    icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
    button.add_child(icon)

func _layout_mouse_icon(button: Button) -> void:
    var icon := button.get_node("MouseIcon") as TextureRect
    icon.size = button.size * Vector2(0.46, 0.60)
    icon.position = (button.size - icon.size) * 0.5

func _attach_pointer_visual(pointer: Control) -> void:
    pointer.set_meta("visual_style", "computer_use")
    pointer.set_meta("hotspot", CURSOR_HOTSPOT)
    var points := PackedVector2Array([
        CURSOR_HOTSPOT,
        Vector2(15, 29),
        Vector2(19.5, 24.5),
        Vector2(24, 33),
        Vector2(27.5, 31),
        Vector2(23, 23),
        Vector2(32, 23),
    ])
    var arrow := Polygon2D.new()
    arrow.name = "Arrow"
    arrow.polygon = points
    arrow.color = COMPUTER_USE_CURSOR_FILL
    arrow.antialiased = true
    pointer.add_child(arrow)
    var outline := Line2D.new()
    outline.name = "Outline"
    outline.points = points
    outline.closed = true
    outline.width = 1.5
    outline.antialiased = true
    outline.default_color = COMPUTER_USE_CURSOR_OUTLINE
    pointer.add_child(outline)
    for point in points:
        _cursor_extent = _cursor_extent.max(point - CURSOR_HOTSPOT)
    _cursor_extent += Vector2.ONE * outline.width * 0.5

func _button_style(
    fill: Color,
    border: Color,
    circular: bool,
    border_width: int = 2
) -> StyleBoxFlat:
    var style := StyleBoxFlat.new()
    style.bg_color = fill
    style.border_color = border
    style.set_border_width_all(border_width)
    style.set_corner_radius_all(999 if circular else 12)
    if circular:
        # The direction pad spans hundreds of pixels on high-density screens.
        style.corner_detail = 20
    return style

func _begin_menu_drag(pointer_y: float) -> void:
    _menu_drag_start_pointer_y = pointer_y
    _menu_drag_grab_offset_y = pointer_y - menu_button.position.y
    _menu_drag_moved = false

func _drag_menu_to(pointer_y: float) -> void:
    if not _menu_drag_moved:
        _menu_drag_moved = absf(
            pointer_y - _menu_drag_start_pointer_y
        ) >= MENU_DRAG_THRESHOLD
    if not _menu_drag_moved:
        return
    var min_y := _safe_rect.position.y
    var max_y := _safe_rect.end.y - menu_button.size.y
    menu_button.position.y = clampf(
        pointer_y - _menu_drag_grab_offset_y,
        min_y,
        max_y
    )
    menu_button.position.x = _safe_rect.end.x - menu_button.size.x
    var menu_y_range := maxf(0.0, max_y - min_y)
    _menu_y_ratio = (
        (menu_button.position.y - min_y) / menu_y_range
        if menu_y_range > 0.0
        else 0.0
    )
    var diameter := clampf(
        minf(_safe_rect.size.x, _safe_rect.size.y) * 0.13,
        BUTTON_MIN_SIZE,
        BUTTON_MAX_SIZE
    )
    var gap := clampf(diameter * 0.13, 6.0, 9.0)
    _layout_menu_options(diameter, gap)

func _finish_menu_drag() -> void:
    if _menu_drag_moved:
        call_deferred("_clear_menu_drag_flag")

func _clear_menu_drag_flag() -> void:
    if _menu_touch_index == -1 and not _menu_mouse_dragging:
        _menu_drag_moved = false

func _toggle_menu() -> void:
    if not _enabled or not _menu_button_enabled:
        return
    if _menu_drag_moved:
        _menu_drag_moved = false
        return
    if _panel_open:
        release_all()
        _reset_cursor_touch_gesture()
        _mouse_mode_blocked_touch_indices.clear()
        _panel_open = false
        _menu_open = true
    else:
        _menu_open = not _menu_open
    _sync_visibility()

func _request_modifier() -> void:
    if not _enabled or not _menu_button_enabled or not _modifier_available:
        return
    release_all()
    _reset_cursor_touch_gesture()
    _mouse_mode_blocked_touch_indices.clear()
    _menu_open = false
    _panel_open = false
    _sync_visibility()
    modifier_requested.emit()

func _request_keyboard() -> void:
    if not _enabled or not _menu_button_enabled:
        return
    release_all()
    _reset_cursor_touch_gesture()
    _mouse_mode_blocked_touch_indices.clear()
    _menu_open = false
    _panel_open = false
    _sync_visibility()
    keyboard_requested.emit()

func _toggle_input_mode() -> void:
    if not _enabled or not _panel_open:
        return
    var next_index := (INPUT_MODES.find(_input_mode) + 1) % INPUT_MODES.size()
    set_input_mode(INPUT_MODES[next_index], true)

func _show_pad_selectors() -> void:
    if _layout_preview or not _enabled or not _menu_button_enabled or not _panel_open:
        return
    _selector_hide_at_msec = Time.get_ticks_msec() + SELECTOR_HIDE_DELAY_MSEC
    profile_button.show()
    input_mode_button.show()

func _advance_selector_visibility(now_msec: int) -> void:
    if not _enabled or not _panel_open or _selector_hide_at_msec == 0:
        return
    if profile_button.button_pressed or input_mode_button.button_pressed:
        _selector_hide_at_msec = now_msec + SELECTOR_HIDE_DELAY_MSEC
    elif now_msec >= _selector_hide_at_msec:
        _selector_hide_at_msec = 0
        # Idle selectors relinquish both hit regions to the game.
        profile_button.hide()
        input_mode_button.hide()

func _sync_input_mode_presentation() -> void:
    if input_mode_button == null:
        return
    match _input_mode:
        INPUT_MODE_TOUCH:
            input_mode_button.text = "Mode: Touch"
            input_mode_button.tooltip_text = "Direct touch mode"
        INPUT_MODE_MOUSE_ONLY:
            input_mode_button.text = "Mode: Mouse only"
            input_mode_button.tooltip_text = "Drag to move, tap to click, two-finger tap to right-click"
        _:
            input_mode_button.text = "Mode: Mouse"
            input_mode_button.tooltip_text = "Virtual mouse mode"
    input_mode_button.set_meta("input_mode", _input_mode)

func _sync_visibility() -> void:
    if menu_button == null:
        return
    var controls_visible := _enabled and _menu_button_enabled
    menu_button.visible = controls_visible and not _layout_preview
    keyboard_button.visible = controls_visible and _menu_open
    virtual_controls_button.visible = controls_visible and _menu_open
    modifier_button.visible = controls_visible and _menu_open and _modifier_available
    var panel_visible := controls_visible and _panel_open
    var mouse_only := _input_mode == INPUT_MODE_MOUSE_ONLY
    var show_virtual_mouse := panel_visible and not is_touch_mode()
    var show_dpad := panel_visible and not mouse_only and Layouts.has_pad(_profile)
    for control in _panel_controls:
        if control == profile_button or control == input_mode_button:
            control.visible = panel_visible and not _layout_preview and _selector_hide_at_msec > 0
        elif control == cursor_handle:
            control.visible = show_virtual_mouse and not _layout_preview
        elif control.has_meta("cap_id"):
            var action: String = control.get_meta("action", "")
            var mouse_key := action in ["mouse_left", "mouse_right"]
            control.visible = panel_visible and not mouse_only and not action.is_empty() and (not mouse_key or show_virtual_mouse)
        else:
            control.visible = show_dpad
    var menu_visible := controls_visible and _menu_open
    if menu_visible != _menu_visible:
        _menu_visible = menu_visible
        menu_open_changed.emit(menu_visible)

func _apply_keyboard_controls_opacity() -> void:
    for control in _panel_controls:
        # The pointer must remain precise even when the surrounding virtual
        # key caps are intentionally subdued.
        var opacity := 1.0 if control == cursor_handle else _keyboard_controls_opacity
        control.self_modulate = Color(1.0, 1.0, 1.0, opacity)
        if control.has_meta("cap_id"):
            var icon := control.get_node_or_null("MouseIcon") as TextureRect
            if icon != null:
                icon.self_modulate.a = opacity

func _press_key(key_code: int) -> void:
    if not _enabled or not _panel_open:
        return
    _held_keys[key_code] = int(_held_keys.get(key_code, 0)) + 1
    if _held_keys[key_code] == 1:
        key_event_requested.emit(true, key_code, _key_modifiers())

func _release_key(key_code: int) -> void:
    if not _held_keys.has(key_code):
        return
    _held_keys[key_code] -= 1
    if _held_keys[key_code] <= 0:
        _held_keys.erase(key_code)
        key_event_requested.emit(false, key_code, _key_modifiers())

func _key_modifiers() -> int:
    return int(_held_keys.has(VK_SHIFT)) | (int(_held_keys.has(VK_ALT)) << 1) | (int(_held_keys.has(VK_CONTROL)) << 2)

func _press_mouse_button(button: int, modifiers: int) -> void:
    if not _enabled or not _panel_open or _held_mouse_buttons.has(modifiers):
        return
    _held_mouse_buttons[modifiers] = {"button": button, "modifiers": modifiers}
    pointer_button_requested.emit(
        true, button, modifiers, cursor_screen_position()
    )

func _release_mouse_button(button: int, modifiers: int) -> void:
    if not _held_mouse_buttons.erase(modifiers):
        return
    pointer_button_requested.emit(
        false, button, modifiers, cursor_screen_position()
    )

func _scroll(delta_y: float) -> void:
    if not _enabled or not _panel_open:
        return
    pointer_scroll_requested.emit(delta_y, cursor_screen_position())

func _press_scroll(delta_y: float) -> void:
    if (
        not _enabled
        or not _panel_open
        or not is_zero_approx(_held_scroll_direction)
    ):
        return
    _held_scroll_direction = delta_y
    _scroll(delta_y)
    _scroll_next_repeat_msec = (
        Time.get_ticks_msec() + SCROLL_HOLD_DELAY_MSEC
    )

func _release_scroll(delta_y: float) -> void:
    if not is_equal_approx(_held_scroll_direction, delta_y):
        return
    _cancel_scroll_hold()

func _cancel_scroll_hold() -> void:
    _held_scroll_direction = 0.0
    _scroll_next_repeat_msec = 0

func _process(_delta: float) -> void:
    var now_msec := Time.get_ticks_msec()
    _advance_scroll_hold(now_msec)
    _advance_selector_visibility(now_msec)

func _advance_scroll_hold(now_msec: int) -> void:
    if (
        is_zero_approx(_held_scroll_direction)
        or now_msec < _scroll_next_repeat_msec
    ):
        return
    var emitted := 0
    while (
        now_msec >= _scroll_next_repeat_msec
        and emitted < SCROLL_HOLD_MAX_CATCH_UP_STEPS
    ):
        _scroll(_held_scroll_direction)
        _scroll_next_repeat_msec += SCROLL_HOLD_REPEAT_MSEC
        emitted += 1
    if now_msec >= _scroll_next_repeat_msec:
        _scroll_next_repeat_msec = now_msec + SCROLL_HOLD_REPEAT_MSEC

func _move_cursor_by(screen_delta: Vector2) -> void:
    var previous := cursor_screen_position()
    cursor_handle.position += screen_delta
    _clamp_cursor()
    var current := cursor_screen_position()
    var delta := current - previous
    if not delta.is_zero_approx():
        pointer_move_requested.emit(current, delta)

func _begin_cursor_touch(index: int, screen_position: Vector2) -> void:
    _cursor_touch_index = index
    _cursor_touch_start_screen_position = screen_position
    _cursor_touch_down_msec = Time.get_ticks_msec()
    _cursor_touch_tap_candidate = true
    _cursor_touch_released = false
    _cursor_secondary_touch_index = -1
    _cursor_secondary_touch_start_screen_position = Vector2.ZERO
    _cursor_secondary_touch_released = false
    _cursor_two_finger_tap_candidate = false
    _begin_cursor_drag(screen_position)

func _begin_cursor_secondary_touch(index: int, screen_position: Vector2) -> void:
    if _cursor_secondary_touch_index != -1:
        _cancel_cursor_two_finger_tap()
        _mouse_mode_blocked_touch_indices[index] = true
        return
    var age_msec := Time.get_ticks_msec() - _cursor_touch_down_msec
    if (
        not _cursor_touch_tap_candidate
        or age_msec > CURSOR_TWO_FINGER_TAP_WINDOW_MSEC
    ):
        _cursor_touch_tap_candidate = false
        _mouse_mode_blocked_touch_indices[index] = true
        return
    _cursor_touch_tap_candidate = false
    _cursor_secondary_touch_index = index
    _cursor_secondary_touch_start_screen_position = screen_position
    _cursor_secondary_touch_released = false
    _cursor_two_finger_tap_candidate = true

func _update_cursor_primary_touch(screen_position: Vector2) -> void:
    var moved_distance := screen_position.distance_to(
        _cursor_touch_start_screen_position
    )
    if _cursor_two_finger_tap_candidate:
        if moved_distance >= CURSOR_TAP_DRAG_THRESHOLD:
            _cancel_cursor_two_finger_tap()
            _drag_cursor_to(screen_position)
        return
    if moved_distance >= CURSOR_TAP_DRAG_THRESHOLD:
        _cursor_touch_tap_candidate = false
    _drag_cursor_to(screen_position)

func _update_cursor_secondary_touch(screen_position: Vector2) -> void:
    if (
        _cursor_two_finger_tap_candidate
        and screen_position.distance_to(
            _cursor_secondary_touch_start_screen_position
        ) >= CURSOR_TAP_DRAG_THRESHOLD
    ):
        _cancel_cursor_two_finger_tap()

func _finish_cursor_primary_touch() -> void:
    _cursor_touch_index = -1
    _cursor_touch_released = true
    _finish_cursor_drag_if_inactive()
    if _cursor_two_finger_tap_candidate:
        _finish_cursor_two_finger_tap_if_ready()
        return
    var should_click := _cursor_touch_tap_candidate
    _reset_cursor_touch_gesture()
    if should_click:
        _click_cursor_button(0, 0)

func _finish_cursor_secondary_touch() -> void:
    _cursor_secondary_touch_index = -1
    _cursor_secondary_touch_released = true
    _finish_cursor_two_finger_tap_if_ready()

func _finish_cursor_two_finger_tap_if_ready() -> void:
    if (
        not _cursor_two_finger_tap_candidate
        or not _cursor_touch_released
        or not _cursor_secondary_touch_released
    ):
        return
    _reset_cursor_touch_gesture()
    _click_cursor_button(1, POINTER_MOD_RIGHT)

func _cancel_cursor_two_finger_tap() -> void:
    _cursor_two_finger_tap_candidate = false
    _cursor_touch_tap_candidate = false
    if _cursor_secondary_touch_index != -1:
        _mouse_mode_blocked_touch_indices[_cursor_secondary_touch_index] = true
    _cursor_secondary_touch_index = -1
    _cursor_secondary_touch_released = false
    _cursor_secondary_touch_start_screen_position = Vector2.ZERO
    if _cursor_touch_released:
        _reset_cursor_touch_gesture()

func _cancel_cursor_tap_for_additional_touch(index: int) -> void:
    if index == _cursor_touch_index or index == _cursor_secondary_touch_index:
        return
    if _cursor_two_finger_tap_candidate:
        _cancel_cursor_two_finger_tap()
    elif _cursor_touch_index != -1:
        _cursor_touch_tap_candidate = false

func _reset_cursor_touch_gesture() -> void:
    _cursor_touch_index = -1
    _cursor_touch_start_screen_position = Vector2.ZERO
    _cursor_touch_down_msec = 0
    _cursor_touch_tap_candidate = false
    _cursor_touch_released = false
    _cursor_secondary_touch_index = -1
    _cursor_secondary_touch_start_screen_position = Vector2.ZERO
    _cursor_secondary_touch_released = false
    _cursor_two_finger_tap_candidate = false
    if not _cursor_mouse_dragging:
        _reset_cursor_drag_position()

func _click_cursor_button(button: int, modifiers: int) -> void:
    if (
        not _enabled
        or not _panel_open
        or is_touch_mode()
        or _held_mouse_buttons.has(modifiers)
    ):
        return
    _press_mouse_button(button, modifiers)
    _release_mouse_button(button, modifiers)

func _begin_cursor_drag(screen_position: Vector2) -> void:
    _cursor_drag_last_screen_position = screen_position
    _cursor_drag_has_position = true

func _drag_cursor_to(screen_position: Vector2) -> void:
    if not _cursor_drag_has_position:
        _begin_cursor_drag(screen_position)
        return
    var screen_delta := screen_position - _cursor_drag_last_screen_position
    _cursor_drag_last_screen_position = screen_position
    _move_cursor_by(screen_delta)

func _finish_cursor_drag_if_inactive() -> void:
    if _cursor_touch_index == -1 and not _cursor_mouse_dragging:
        _reset_cursor_drag_position()

func _reset_cursor_drag_position() -> void:
    _cursor_drag_has_position = false
    _cursor_drag_last_screen_position = Vector2.ZERO

func _clamp_cursor() -> void:
    if cursor_handle == null or _window_size.x <= 0.0 or _window_size.y <= 0.0:
        return
    # Buttons stay in the safe area. Games can place hover targets all the
    # way to the window edge, including below the iOS home indicator inset.
    var tip := (cursor_handle.position + CURSOR_HOTSPOT).clamp(Vector2.ZERO, _window_size)
    cursor_handle.position = tip - CURSOR_HOTSPOT

    # Mirror only the artwork around its tip so it stays visible at the edge.
    var facing := Vector2(
        -1.0 if tip.x + _cursor_extent.x > _window_size.x else 1.0,
        -1.0 if tip.y + _cursor_extent.y > _window_size.y else 1.0
    )
    if facing != _cursor_facing:
        _cursor_facing = facing
        for part in cursor_handle.get_children():
            part.scale = facing
            part.position = CURSOR_HOTSPOT * (Vector2.ONE - facing)

func _event_position(event: InputEvent) -> Vector2:
    if event is InputEventScreenTouch:
        return (event as InputEventScreenTouch).position
    if event is InputEventScreenDrag:
        return (event as InputEventScreenDrag).position
    if event is InputEventMouseButton:
        return (event as InputEventMouseButton).position
    if event is InputEventMouseMotion:
        return (event as InputEventMouseMotion).position
    return Vector2(-1.0, -1.0)

func _visible_interactive_control_at(screen_position: Vector2) -> bool:
    for control in _interactive_controls:
        if (
            control.is_visible_in_tree()
            and control.get_global_rect().has_point(screen_position)
        ):
            return true
    return false
