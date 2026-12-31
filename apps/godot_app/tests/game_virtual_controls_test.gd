extends SceneTree

const GameVirtualControls = preload("res://scripts/game_virtual_controls.gd")
const AetherDesignTokens = preload("res://scripts/ui/aether_design_tokens.gd")
const NativeGameControls = preload("res://scripts/native_game_controls.gd")

class NativeControlsHost:
    extends Control
    var ui_tokens = AetherDesignTokens.new()
    var game_virtual_input_mode := GameVirtualControls.INPUT_MODE_TOUCH
    var game_virtual_menu_enabled := true
    var game_virtual_keyboard_opacity := 1.0

    func _on_game_virtual_input_mode_changed(mode: String) -> void:
        game_virtual_input_mode = mode

var _key_events: Array[Dictionary] = []
var _pointer_moves: Array[Dictionary] = []
var _pointer_buttons: Array[Dictionary] = []
var _scroll_events: Array[Dictionary] = []
var _keyboard_requests := 0
var _virtual_requests := 0
var _input_modes: Array[String] = []

func _initialize() -> void:
    call_deferred("_run")

func _run() -> void:
    var controls = GameVirtualControls.new()
    root.add_child(controls)
    controls.setup(AetherDesignTokens.new())
    controls.key_event_requested.connect(func(
        pressed: bool,
        key_code: int,
        modifiers: int
    ):
        _key_events.append({
            "pressed": pressed,
            "key_code": key_code,
            "modifiers": modifiers,
        })
    )
    controls.pointer_move_requested.connect(func(position: Vector2, delta: Vector2):
        _pointer_moves.append({"position": position, "delta": delta})
    )
    controls.pointer_button_requested.connect(func(
        pressed: bool,
        button: int,
        modifiers: int,
        position: Vector2
    ):
        _pointer_buttons.append({
            "pressed": pressed,
            "button": button,
            "modifiers": modifiers,
            "position": position,
        })
    )
    controls.pointer_scroll_requested.connect(func(delta_y: float, position: Vector2):
        _scroll_events.append({"delta_y": delta_y, "position": position})
    )
    controls.keyboard_requested.connect(func(): _keyboard_requests += 1)
    controls.virtual_controls_requested.connect(func(): _virtual_requests += 1)
    controls.input_mode_changed.connect(func(mode: String): _input_modes.append(mode))

    var safe_rect := Rect2(Vector2(44, 0), Vector2(756, 369))
    controls.layout(Vector2(844, 390), safe_rect)
    controls.set_enabled(true)
    await process_frame

    if (
        not controls.menu_button.visible
        or controls.is_menu_open()
        or controls.is_panel_open()
        or controls.keyboard_button.visible
        or controls.virtual_controls_button.visible
        or controls.escape_button.visible
    ):
        _fail("collapsed state must expose only the edge Menu entry")
        return
    if not safe_rect.encloses(controls.menu_button.get_global_rect()):
        _fail("Menu escaped the mobile safe area")
        return
    if not is_equal_approx(
        controls.menu_button.get_global_rect().end.x,
        safe_rect.end.x
    ):
        _fail("Menu is not flush with the safe-area edge")
        return
    if not is_equal_approx(
        controls.menu_button.get_global_rect().position.y,
        safe_rect.position.y
    ):
        _fail("Menu does not start at the top edge")
        return
    if not controls.menu_button.size.is_equal_approx(
        GameVirtualControls.MENU_BUTTON_SIZE
    ):
        _fail("edge Menu does not use the compact DESIGN.md button size")
        return
    if (
        not controls.menu_button.text.is_empty()
        or controls.menu_button.get_node_or_null("MenuIcon") == null
    ):
        _fail("edge Menu must render as an icon without a text label")
        return
    var menu_style := controls.menu_button.get_theme_stylebox(
        "normal"
    ) as StyleBoxFlat
    if (
        menu_style == null
        or menu_style.bg_color.a < 0.75
        or menu_style.corner_radius_top_left < controls.menu_button.size.y * 0.5
        or menu_style.corner_radius_bottom_left < controls.menu_button.size.y * 0.5
        or menu_style.corner_radius_top_right != 0
        or menu_style.corner_radius_bottom_right != 0
    ):
        _fail("edge Menu is missing its visible right-edge semicircle")
        return

    var hidden_menu_position: Vector2 = (
        controls.menu_button.get_global_rect().get_center()
    )
    controls.set_menu_button_enabled(false)
    await process_frame
    if (
        controls.visible
        or controls.menu_button.visible
        or controls.is_menu_open()
        or controls.is_panel_open()
    ):
        _fail("disabled edge Menu still renders virtual controls")
        return
    var hidden_menu_touch := InputEventScreenTouch.new()
    hidden_menu_touch.index = 30
    hidden_menu_touch.pressed = true
    hidden_menu_touch.position = hidden_menu_position
    if controls.routes_pointer(hidden_menu_touch):
        _fail("disabled edge Menu retained an invisible input target")
        return
    controls.dismiss_keyboard_button.text = "Hide keyboard"
    controls.set_keyboard_top(208.0)
    await process_frame
    var dismiss_rect: Rect2 = controls.dismiss_keyboard_button.get_global_rect()
    var dismiss_touch := InputEventScreenTouch.new()
    dismiss_touch.pressed = true
    dismiss_touch.position = dismiss_rect.get_center()
    if (
        not controls.dismiss_keyboard_button.is_visible_in_tree()
        or not safe_rect.encloses(dismiss_rect)
        or dismiss_rect.end.y > 208.0
        or not controls.routes_pointer(dismiss_touch)
        or controls.menu_button.visible
    ):
        _fail("keyboard dismissal must remain reachable above the keyboard without the edge menu")
        return
    controls.set_keyboard_top(-1.0)
    if controls.visible or controls.routes_pointer(dismiss_touch):
        _fail("keyboard dismissal left an invisible input target")
        return
    controls.set_menu_button_enabled(true)
    await process_frame
    if not controls.visible or not controls.menu_button.visible:
        _fail("default-enabled edge Menu did not return after re-enabling")
        return

    var menu_x: float = controls.menu_button.position.x
    var menu_drag_down := InputEventScreenTouch.new()
    menu_drag_down.index = 3
    menu_drag_down.pressed = true
    menu_drag_down.position = controls.menu_button.get_global_rect().get_center()
    if not controls.routes_pointer(menu_drag_down):
        _fail("Menu drag press was not captured")
        return
    var menu_drag := InputEventScreenDrag.new()
    menu_drag.index = 3
    menu_drag.position = menu_drag_down.position + Vector2(-120, 86)
    if not controls.routes_pointer(menu_drag):
        _fail("Menu drag motion was not captured")
        return
    var menu_drag_up := InputEventScreenTouch.new()
    menu_drag_up.index = 3
    menu_drag_up.pressed = false
    menu_drag_up.position = menu_drag.position
    if not controls.routes_pointer(menu_drag_up):
        _fail("Menu drag release was not captured")
        return
    controls.menu_button.emit_signal("pressed")
    if controls.is_menu_open():
        _fail("dragging Menu unexpectedly activated it")
        return
    await process_frame
    if (
        not is_equal_approx(controls.menu_button.position.x, menu_x)
        or controls.menu_button.position.y <= safe_rect.position.y
    ):
        _fail("Menu drag must change only its Y position")
        return
    controls.menu_button.emit_signal("pressed")
    if (
        not controls.is_menu_open()
        or controls.is_panel_open()
        or not controls.keyboard_button.visible
        or not controls.virtual_controls_button.visible
        or controls.input_mode_button.visible
        or controls.profile_button.visible
    ):
        _fail("Menu did not expose keyboard and virtual-control choices")
        return
    if (
        not safe_rect.encloses(controls.keyboard_button.get_global_rect())
        or not safe_rect.encloses(
            controls.virtual_controls_button.get_global_rect()
        )
    ):
        _fail("Menu options escaped the mobile safe area after dragging")
        return
    controls.keyboard_button.emit_signal("pressed")
    if _keyboard_requests != 1 or controls.is_menu_open():
        _fail("soft-keyboard action was not routed")
        return

    controls.menu_button.emit_signal("pressed")
    controls.virtual_controls_button.emit_signal("pressed")
    await process_frame
    if not controls.is_panel_open() or _virtual_requests != 1:
        _fail("virtual-control panel did not open")
        return
    controls.set_keyboard_controls_opacity(0.55)
    if (
        not is_equal_approx(controls.keyboard_controls_opacity(), 0.55)
        or not is_equal_approx(controls.escape_button.self_modulate.a, 0.55)
        or not is_equal_approx(controls.dpad_backdrop.self_modulate.a, 0.55)
        or not is_equal_approx(controls.cursor_handle.self_modulate.a, 1.0)
    ):
        _fail("keyboard-control opacity did not apply without dimming the cursor")
        return
    controls.set_keyboard_controls_opacity(0.0)
    if not is_equal_approx(
        controls.keyboard_controls_opacity(),
        GameVirtualControls.KEYBOARD_CONTROLS_OPACITY_MIN
    ):
        _fail("keyboard-control opacity did not clamp to its safe minimum")
        return
    controls.set_keyboard_controls_opacity(1.0)
    var required_controls: Array[Control] = [
        controls.escape_button, controls.control_button,
        controls.w_button, controls.a_button, controls.s_button, controls.d_button,
        controls.enter_button, controls.space_button,
        controls.mouse_left_button, controls.mouse_right_button,
        controls.scroll_up_button, controls.scroll_down_button,
        controls.cursor_handle, controls.profile_button, controls.input_mode_button,
    ]
    required_controls.append_array(controls.digit_buttons)
    for control in required_controls:
        if not control.visible or not safe_rect.encloses(control.get_global_rect()):
            _fail("required control is hidden or outside safe area: %s" % control.name)
            return
    var portrait := Rect2(0, 24, 393, 794)
    controls.layout(Vector2(393, 852), portrait)
    var layout_rect: Rect2 = controls.profile_button.get_global_rect()
    var mode_rect: Rect2 = controls.input_mode_button.get_global_rect()
    var mode_font: Font = controls.input_mode_button.get_theme_font("font")
    var mode_size: int = controls.input_mode_button.get_theme_font_size("font_size")
    var mode_padding: Vector2 = controls.input_mode_button.get_theme_stylebox("normal").get_minimum_size()
    var longest_mode := mode_font.get_string_size("Mode: Mouse only", HORIZONTAL_ALIGNMENT_LEFT, -1, mode_size)
    if (
        layout_rect.position.x <= controls.escape_button.get_global_rect().end.x
        or mode_rect.end.x >= controls.digit_buttons[0].get_global_rect().position.x
        or mode_rect.position.x - layout_rect.end.x != GameVirtualControls.SELECTOR_GAP
        or longest_mode.x + mode_padding.x > mode_rect.size.x
    ):
        _fail("portrait selectors overlap the keys or clip the current input mode")
        return
    controls.layout(Vector2(844, 390), safe_rect)
    if (
        controls.input_mode() != GameVirtualControls.INPUT_MODE_MOUSE
        or controls.is_touch_mode()
        or controls.input_mode_button.text != "Mode: Mouse"
        or controls.input_mode_button.get_meta("input_mode", "") != "mouse"
    ):
        _fail("virtual controls did not default to mouse mode")
        return

    var reference_circles: Array[Button] = [
        controls.escape_button,
        controls.control_button,
        controls.enter_button,
        controls.space_button,
        controls.mouse_left_button,
        controls.mouse_right_button,
        controls.scroll_up_button,
        controls.scroll_down_button,
    ]
    reference_circles.append_array(controls.digit_buttons)
    for button in reference_circles:
        if not is_equal_approx(button.size.x, button.size.y):
            _fail("UU-style control is not circular: %s" % button.name)
            return
        var normal_style := button.get_theme_stylebox("normal") as StyleBoxFlat
        if normal_style == null or normal_style.corner_radius_top_left < button.size.x * 0.5:
            _fail("UU-style circular treatment is missing: %s" % button.name)
            return

    var dpad_rect: Rect2 = controls.dpad_backdrop.get_global_rect()
    for direction in [
        controls.w_button,
        controls.a_button,
        controls.s_button,
        controls.d_button,
    ]:
        if not dpad_rect.encloses(direction.get_global_rect()):
            _fail("direction escaped the UU-style circular pad: %s" % direction.name)
            return
    if controls.dpad_backdrop.size.x < controls.w_button.size.x * 2.5:
        _fail("direction pad is not the large UU-style disc")
        return
    for direction in [
        controls.w_button,
        controls.a_button,
        controls.s_button,
        controls.d_button,
    ]:
        if direction.mouse_filter != Control.MOUSE_FILTER_IGNORE:
            _fail("direction label still intercepts joystick drags: %s" % direction.name)
            return

    var dpad_home: Vector2 = controls.dpad_center.get_global_rect().get_center()
    var dpad_down := InputEventScreenTouch.new()
    dpad_down.index = 21
    dpad_down.pressed = true
    dpad_down.position = dpad_home
    if not controls.routes_pointer(dpad_down) or not _key_events.is_empty():
        _fail("joystick center did not capture its touch dead zone")
        return
    var dpad_drag := InputEventScreenDrag.new()
    dpad_drag.index = dpad_down.index
    dpad_drag.position = dpad_home + Vector2(-24.0, -24.0)
    if not controls.routes_pointer(dpad_drag):
        _fail("joystick diagonal drag was not captured")
        return
    if not controls.dpad_center.get_global_rect().get_center().is_equal_approx(
        dpad_drag.position
    ):
        _fail("joystick center did not follow the touch position")
        return
    if _key_events != [
        {"pressed": true, "key_code": 0x57, "modifiers": 0},
        {"pressed": true, "key_code": 0x41, "modifiers": 0},
    ]:
        _fail("upper-left joystick diagonal did not hold W+A: %s" % [_key_events])
        return
    if (
        not controls.w_button.button_pressed
        or not controls.a_button.button_pressed
        or controls.s_button.button_pressed
        or controls.d_button.button_pressed
    ):
        _fail("upper-left joystick did not highlight W+A")
        return
    dpad_drag.position = dpad_home + Vector2(24.0, -24.0)
    if not controls.routes_pointer(dpad_drag):
        _fail("joystick direction change was not captured")
        return
    if _key_events.slice(2) != [
        {"pressed": false, "key_code": 0x41, "modifiers": 0},
        {"pressed": true, "key_code": 0x44, "modifiers": 0},
    ]:
        _fail("upper-right joystick diagonal did not switch from A to D")
        return
    if (
        not controls.w_button.button_pressed
        or controls.a_button.button_pressed
        or controls.s_button.button_pressed
        or not controls.d_button.button_pressed
    ):
        _fail("upper-right joystick did not switch highlight from A to D")
        return
    var dpad_up := InputEventScreenTouch.new()
    dpad_up.index = dpad_down.index
    dpad_up.pressed = false
    dpad_up.position = dpad_drag.position
    if not controls.routes_pointer(dpad_up):
        _fail("joystick release was not captured")
        return
    if (
        not controls.dpad_center.get_global_rect().get_center().is_equal_approx(
            dpad_home
        )
        or not controls._dpad_held_keys.is_empty()
        or controls.w_button.button_pressed
        or controls.a_button.button_pressed
        or controls.s_button.button_pressed
        or controls.d_button.button_pressed
        or _key_events.slice(4) != [
            {"pressed": false, "key_code": 0x57, "modifiers": 0},
            {"pressed": false, "key_code": 0x44, "modifiers": 0},
        ]
    ):
        _fail("joystick release did not recenter and release W+D")
        return
    _key_events.clear()

    var dpad_mouse_down := InputEventMouseButton.new()
    dpad_mouse_down.button_index = MOUSE_BUTTON_LEFT
    dpad_mouse_down.pressed = true
    dpad_mouse_down.position = dpad_home + Vector2(24.0, 0.0)
    if not controls.routes_pointer(dpad_mouse_down):
        _fail("mouse-driven joystick press was not captured")
        return
    var dpad_mouse_drag := InputEventMouseMotion.new()
    dpad_mouse_drag.position = dpad_home + Vector2(0.0, 24.0)
    if not controls.routes_pointer(dpad_mouse_drag):
        _fail("mouse-driven joystick drag was not captured")
        return
    dpad_mouse_down.pressed = false
    dpad_mouse_down.position = dpad_mouse_drag.position
    if not controls.routes_pointer(dpad_mouse_down):
        _fail("mouse-driven joystick release was not captured")
        return
    if _key_events != [
        {"pressed": true, "key_code": 0x44, "modifiers": 0},
        {"pressed": false, "key_code": 0x44, "modifiers": 0},
        {"pressed": true, "key_code": 0x53, "modifiers": 0},
        {"pressed": false, "key_code": 0x53, "modifiers": 0},
    ]:
        _fail("mouse joystick did not switch from D to S: %s" % [_key_events])
        return
    if not controls.dpad_center.get_global_rect().get_center().is_equal_approx(
        dpad_home
    ):
        _fail("mouse joystick did not recenter on release")
        return
    _key_events.clear()
    if (
        controls.mouse_left_button.get_node_or_null("MouseIcon") == null
        or controls.mouse_right_button.get_node_or_null("MouseIcon") == null
    ):
        _fail("mouse buttons are missing the UU-style mouse icons")
        return
    var scroll_up_rect: Rect2 = controls.scroll_up_button.get_global_rect()
    var scroll_down_rect: Rect2 = controls.scroll_down_button.get_global_rect()
    if (
        scroll_up_rect.intersects(scroll_down_rect)
        or scroll_up_rect.intersects(controls.escape_button.get_global_rect())
        or scroll_down_rect.intersects(controls.dpad_backdrop.get_global_rect())
        or not is_equal_approx(scroll_up_rect.position.x, scroll_down_rect.position.x)
        or scroll_down_rect.position.y <= scroll_up_rect.end.y
        or controls.scroll_up_button.text != "▲"
        or controls.scroll_down_button.text != "▼"
    ):
        _fail("scroll actions are not two separate vertical buttons")
        return
    var cursor: Control = controls.cursor_handle
    var cursor_arrow := cursor.get_node_or_null("Arrow") as Polygon2D
    var cursor_arrow_glow := cursor.get_node_or_null("ArrowGlow") as Line2D
    var cursor_outline := cursor.get_node_or_null("Outline") as Line2D
    if (
        cursor.get_meta("visual_style", "") != "computer_use"
        or cursor.get_meta("hotspot", Vector2.ZERO) != GameVirtualControls.CURSOR_HOTSPOT
        or cursor.get_node_or_null("Glow") != null
        or cursor_arrow == null
        or cursor_arrow_glow != null
        or cursor_outline == null
        or cursor.get_node_or_null("Shadow") != null
    ):
        _fail("Computer Use cursor must not include glow or shadow layers")
        return
    if (
        cursor.size.x < 40.0
        or cursor_arrow.polygon.size() != 7
        or cursor_arrow.color.get_luminance() > 0.2
        or cursor_arrow.color.a < 0.8
        or cursor_outline.default_color.b < 0.8
        or cursor_outline.default_color.a < 0.9
    ):
        _fail("Computer Use cursor arrow shape or palette is incorrect")
        return
    if controls.digit_buttons[3].get_global_rect().intersects(
        controls.menu_button.get_global_rect()
    ):
        _fail("edge Menu overlaps the numeric controls")
        return
    if not controls.cursor_screen_position().is_equal_approx(
        controls.cursor_handle.get_global_rect().position
        + GameVirtualControls.CURSOR_HOTSPOT
    ):
        _fail("cursor pointer position is not anchored to the arrow tip")
        return

    controls._move_cursor_by(Vector2(0.0, safe_rect.size.y * 2.0))
    var cursor_at_bottom := controls.cursor_screen_position()
    if not is_equal_approx(cursor_at_bottom.y, 390.0):
        _fail("safe-area inset blocked the virtual pointer from the window bottom")
        return
    for point in cursor_arrow.polygon:
        var drawn_point := cursor_arrow.to_global(point)
        if drawn_point.y > 390.01:
            _fail("bottom-edge pointer disappeared below the window")
            return
    if not cursor_arrow.to_global(cursor_arrow.polygon[0]).is_equal_approx(cursor_at_bottom):
        _fail("arrow tip and button coordinates differ at the window bottom")
        return
    var bottom_move_count := _pointer_moves.size()
    controls._move_cursor_by(Vector2(0.0, 80.0))
    if (
        not controls.cursor_screen_position().is_equal_approx(cursor_at_bottom)
        or _pointer_moves.size() != bottom_move_count
    ):
        _fail("cursor kept moving after its tip reached the bottom edge")
        return
    controls.set_modifier_available(true)
    controls.set_modifier_available(false)
    controls.set_layout_profile(GameVirtualControls.Layouts.first_profile())
    controls.layout(Vector2(844, 390), safe_rect)
    if not controls.cursor_screen_position().is_equal_approx(cursor_at_bottom):
        _fail("bottom-edge cursor was recentered during safe-area layout")
        return
    controls._move_cursor_by(Vector2(-1000, -1000))
    if not controls.cursor_screen_position().is_equal_approx(Vector2.ZERO):
        _fail("virtual pointer cannot reach the top-left corner")
        return
    controls._move_cursor_by(Vector2(1000, 1000))
    if not controls.cursor_screen_position().is_equal_approx(Vector2(844, 390)):
        _fail("virtual pointer cannot reach the bottom-right corner")
        return
    for point in cursor_arrow.polygon:
        var corner_point := cursor_arrow.to_global(point)
        if corner_point.x > 844.01 or corner_point.y > 390.01:
            _fail("pointer artwork was clipped at the bottom-right corner")
            return
    controls._move_cursor_by(safe_rect.get_center() - controls.cursor_screen_position())
    _pointer_moves.clear()

    var cursor_before_full_screen_drag := controls.cursor_screen_position()
    var emulated_down := InputEventMouseButton.new()
    # Touch ownership must not depend on recognizing a particular device id.
    emulated_down.device = 7
    emulated_down.button_index = MOUSE_BUTTON_LEFT
    emulated_down.pressed = true
    emulated_down.position = safe_rect.get_center() + Vector2(0, -96)
    if not controls.routes_pointer(emulated_down):
        _fail("iOS emulated press was not captured before ScreenTouch")
        return
    var outside := InputEventScreenTouch.new()
    outside.index = 11
    outside.pressed = true
    outside.position = safe_rect.get_center() + Vector2(0, -70)
    if not controls.routes_pointer(outside):
        _fail("mouse mode leaked a direct touch into the game")
        return
    var stale_emulated_motion := InputEventMouseMotion.new()
    stale_emulated_motion.device = 7
    stale_emulated_motion.position = emulated_down.position + Vector2(0, -28)
    if (
        not controls.routes_pointer(stale_emulated_motion)
        or not _pointer_moves.is_empty()
        or not controls.cursor_screen_position().is_equal_approx(
            cursor_before_full_screen_drag
        )
    ):
        _fail("ScreenTouch did not take ownership from the offset emulated track")
        return
    # The same iOS event reaches both Main._input and the game viewport's
    # gui_input callback. Re-routing the press must not classify its own touch
    # index as a blocked second finger.
    if not controls.routes_pointer(outside):
        _fail("mouse mode lost a repeated iOS touch press")
        return
    var outside_drag := InputEventScreenDrag.new()
    outside_drag.index = outside.index
    outside_drag.relative = Vector2(12, 8)
    outside_drag.position = outside.position + outside_drag.relative
    if not controls.owns_viewport_pointer(outside_drag):
        _fail("mouse mode did not reserve localized viewport pointer copies")
        return
    if (
        not controls.routes_pointer(outside_drag)
        or _pointer_moves.size() != 1
        or not controls.cursor_screen_position().is_equal_approx(
            cursor_before_full_screen_drag + outside_drag.relative
        )
    ):
        _fail("mouse mode did not move the cursor from the full-screen touchpad")
        return
    if (
        not controls.routes_pointer(outside_drag)
        or _pointer_moves.size() != 1
    ):
        _fail("repeated iOS drag event moved the cursor twice")
        return
    var outside_up := InputEventScreenTouch.new()
    outside_up.index = outside.index
    outside_up.pressed = false
    outside_up.position = outside_drag.position
    if not controls.routes_pointer(outside_up):
        _fail("mouse mode lost its full-screen touchpad release")
        return
    var outside_mouse := InputEventMouseButton.new()
    outside_mouse.device = GameVirtualControls.INPUT_DEVICE_ID_EMULATION
    outside_mouse.button_index = MOUSE_BUTTON_LEFT
    outside_mouse.pressed = true
    outside_mouse.position = outside.position
    if not controls.routes_pointer(outside_mouse):
        _fail("mouse mode leaked a hardware click into the game")
        return
    var outside_mouse_motion := InputEventMouseMotion.new()
    outside_mouse_motion.device = GameVirtualControls.INPUT_DEVICE_ID_EMULATION
    outside_mouse_motion.relative = Vector2(-7, 5)
    outside_mouse_motion.position = outside_mouse.position + outside_mouse_motion.relative
    if (
        not controls.routes_pointer(outside_mouse_motion)
        or _pointer_moves.size() != 2
    ):
        _fail("mouse mode did not support iOS emulated-mouse dragging")
        return
    if (
        not controls.routes_pointer(outside_mouse_motion)
        or _pointer_moves.size() != 2
    ):
        _fail("repeated iOS emulated-mouse motion moved the cursor twice")
        return
    outside_mouse.pressed = false
    outside_mouse.position = outside_mouse_motion.position
    if not controls.routes_pointer(outside_mouse):
        _fail("mouse mode lost the full-screen hardware drag release")
        return
    var inside := InputEventScreenTouch.new()
    inside.pressed = true
    inside.position = controls.escape_button.get_global_rect().get_center()
    if not controls.routes_pointer(inside):
        _fail("pointer on Esc leaked into the game")
        return

    controls.input_mode_button.emit_signal("pressed")
    await process_frame
    if (
        not controls.is_touch_mode()
        or controls.input_mode_button.text != "Mode: Touch"
        or controls.cursor_handle.visible
        or controls.mouse_left_button.visible
        or controls.mouse_right_button.visible
        or not controls.escape_button.visible
        or _input_modes != [GameVirtualControls.INPUT_MODE_TOUCH]
    ):
        _fail("touch mode presentation or change signal is incorrect")
        return
    var direct_touch := InputEventScreenTouch.new()
    direct_touch.index = 12
    direct_touch.pressed = true
    direct_touch.position = outside.position
    if controls.routes_pointer(direct_touch):
        _fail("touch mode did not pass direct game touch through")
        return
    if controls.owns_viewport_pointer(direct_touch):
        _fail("touch mode blocked direct viewport touch input")
        return
    if controls.routes_pointer(outside_mouse):
        _fail("touch mode did not pass direct hardware clicks through")
        return
    var hidden_cursor_touch := InputEventScreenTouch.new()
    hidden_cursor_touch.index = 13
    hidden_cursor_touch.pressed = true
    hidden_cursor_touch.position = controls.cursor_screen_position()
    if controls.routes_pointer(hidden_cursor_touch):
        _fail("hidden touch-mode cursor still captured input")
        return
    controls.input_mode_button.emit_signal("pressed")
    await process_frame
    if (
        controls.input_mode() != GameVirtualControls.INPUT_MODE_MOUSE_ONLY
        or controls.input_mode_button.text != "Mode: Mouse only"
        or not controls.cursor_handle.visible
        or controls.is_touch_mode()
        or controls.pointer_regions() != [safe_rect]
    ):
        _fail("mouse-only mode did not retain the shared virtual pointer")
        return
    for control in required_controls + [controls.dpad_backdrop, controls.dpad_center]:
        if control.visible and control not in [controls.cursor_handle, controls.profile_button, controls.input_mode_button]:
            _fail("mouse-only mode still displays a pad control: %s" % control.name)
            return

    # Former keyboard/joystick regions must now behave like the trackpad.
    _key_events.clear()
    _pointer_buttons.clear()
    var mouse_only_position: Vector2 = controls.dpad_backdrop.get_global_rect().get_center()
    for contact in [[31, true], [31, false], [31, true], [32, true], [31, false], [32, false]]:
        var touch := InputEventScreenTouch.new()
        touch.index = contact[0]
        touch.pressed = contact[1]
        touch.position = mouse_only_position + Vector2(20.0 if touch.index == 32 else 0.0, 0.0)
        if not controls.routes_pointer(touch) or not controls.owns_viewport_pointer(touch):
            _fail("mouse-only mode lost trackpad touch ownership")
            return
    if (
        not _key_events.is_empty()
        or _pointer_buttons.size() != 4
        or _pointer_buttons[0].button != 0 or not _pointer_buttons[0].pressed
        or _pointer_buttons[1].button != 0 or _pointer_buttons[1].pressed
        or _pointer_buttons[2].button != 1 or not _pointer_buttons[2].pressed
        or _pointer_buttons[3].button != 1 or _pointer_buttons[3].pressed
    ):
        _fail("mouse-only mode did not route single/double-finger taps as left/right clicks")
        return

    controls.input_mode_button.emit_signal("pressed")
    await process_frame
    if (
        controls.is_touch_mode()
        or not controls.cursor_handle.visible
        or not controls.mouse_left_button.visible
        or not controls.mouse_right_button.visible
        or _input_modes != [
            GameVirtualControls.INPUT_MODE_TOUCH,
            GameVirtualControls.INPUT_MODE_MOUSE_ONLY,
            GameVirtualControls.INPUT_MODE_MOUSE,
        ]
    ):
        _fail("switching back did not restore mouse-mode controls")
        return

    _pointer_buttons.clear()
    var button_area_down := InputEventScreenTouch.new()
    button_area_down.index = 20
    button_area_down.pressed = true
    button_area_down.position = controls.escape_button.get_global_rect().get_center()
    var button_area_up := InputEventScreenTouch.new()
    button_area_up.index = button_area_down.index
    button_area_up.pressed = false
    button_area_up.position = button_area_down.position
    controls.routes_pointer(button_area_down)
    controls.routes_pointer(button_area_up)
    if not _pointer_buttons.is_empty():
        _fail("a virtual-key touch was misclassified as a trackpad click")
        return

    if _key_events != [
        {"pressed": true, "key_code": 0x1b, "modifiers": 0},
        {"pressed": false, "key_code": 0x1b, "modifiers": 0},
    ]:
        _fail("a raw touch on the virtual Escape button did not deliver exactly one keystroke")
        return
    _key_events.clear()

    var tap_position := (
        safe_rect.position + safe_rect.size * Vector2(0.55, 0.28)
    )
    var click_cursor_position := controls.cursor_screen_position()
    var single_tap_down := InputEventScreenTouch.new()
    single_tap_down.index = 21
    single_tap_down.pressed = true
    single_tap_down.position = tap_position
    var single_tap_up := InputEventScreenTouch.new()
    single_tap_up.index = single_tap_down.index
    single_tap_up.pressed = false
    single_tap_up.position = tap_position
    if (
        not controls.routes_pointer(single_tap_down)
        or not controls.routes_pointer(single_tap_up)
        or _pointer_buttons.size() != 2
        or not _pointer_buttons[0].pressed
        or _pointer_buttons[0].button != 0
        or _pointer_buttons[0].modifiers != 0
        or _pointer_buttons[1].pressed
        or _pointer_buttons[1].button != 0
        or not _pointer_buttons[0].position.is_equal_approx(
            click_cursor_position
        )
        or not _pointer_buttons[1].position.is_equal_approx(
            click_cursor_position
        )
    ):
        _fail("single-finger trackpad tap did not emit a left click")
        return

    _pointer_buttons.clear()
    var two_finger_first_down := InputEventScreenTouch.new()
    two_finger_first_down.index = 22
    two_finger_first_down.pressed = true
    two_finger_first_down.position = tap_position
    var two_finger_second_down := InputEventScreenTouch.new()
    two_finger_second_down.index = 23
    two_finger_second_down.pressed = true
    two_finger_second_down.position = tap_position + Vector2(-32.0, 0.0)
    controls.routes_pointer(two_finger_first_down)
    controls.routes_pointer(two_finger_second_down)
    var two_finger_first_up := InputEventScreenTouch.new()
    two_finger_first_up.index = two_finger_first_down.index
    two_finger_first_up.pressed = false
    two_finger_first_up.position = two_finger_first_down.position
    controls.routes_pointer(two_finger_first_up)
    if not _pointer_buttons.is_empty():
        _fail("two-finger tap clicked before both fingers were released")
        return
    var two_finger_second_up := InputEventScreenTouch.new()
    two_finger_second_up.index = two_finger_second_down.index
    two_finger_second_up.pressed = false
    two_finger_second_up.position = two_finger_second_down.position
    controls.routes_pointer(two_finger_second_up)
    if (
        _pointer_buttons.size() != 2
        or not _pointer_buttons[0].pressed
        or _pointer_buttons[0].button != 1
        or _pointer_buttons[0].modifiers != 0x10
        or _pointer_buttons[1].pressed
        or _pointer_buttons[1].button != 1
        or _pointer_buttons[1].modifiers != 0x10
        or not _pointer_buttons[0].position.is_equal_approx(
            click_cursor_position
        )
        or not _pointer_buttons[1].position.is_equal_approx(
            click_cursor_position
        )
    ):
        _fail("two-finger trackpad tap did not emit a right click")
        return

    _pointer_buttons.clear()
    two_finger_first_down.index = 24
    two_finger_second_down.index = 25
    controls.routes_pointer(two_finger_first_down)
    controls.routes_pointer(two_finger_second_down)
    var two_finger_drag := InputEventScreenDrag.new()
    two_finger_drag.index = two_finger_second_down.index
    two_finger_drag.position = (
        two_finger_second_down.position
        + Vector2(GameVirtualControls.CURSOR_TAP_DRAG_THRESHOLD + 2.0, 0.0)
    )
    two_finger_drag.relative = Vector2(
        GameVirtualControls.CURSOR_TAP_DRAG_THRESHOLD + 2.0,
        0.0
    )
    controls.routes_pointer(two_finger_drag)
    two_finger_second_up.index = two_finger_second_down.index
    two_finger_second_up.position = two_finger_drag.position
    two_finger_first_up.index = two_finger_first_down.index
    controls.routes_pointer(two_finger_second_up)
    controls.routes_pointer(two_finger_first_up)
    if not _pointer_buttons.is_empty():
        _fail("a two-finger drag was misclassified as a right click")
        return

    controls.escape_button.emit_signal("button_down")
    controls.escape_button.emit_signal("button_down")
    controls.escape_button.emit_signal("button_up")
    controls.control_button.emit_signal("button_down")
    controls.control_button.emit_signal("button_up")
    controls.w_button.emit_signal("button_down")
    controls.w_button.emit_signal("button_up")
    controls.digit_buttons[3].emit_signal("button_down")
    controls.digit_buttons[3].emit_signal("button_up")
    controls.enter_button.emit_signal("button_down")
    controls.enter_button.emit_signal("button_up")
    controls.space_button.emit_signal("button_down")
    controls.space_button.emit_signal("button_up")
    var expected_keys := [
        {"pressed": true, "key_code": 0x1B, "modifiers": 0},
        {"pressed": false, "key_code": 0x1B, "modifiers": 0},
        {"pressed": true, "key_code": 0x11, "modifiers": 0x04},
        {"pressed": false, "key_code": 0x11, "modifiers": 0},
        {"pressed": true, "key_code": 0x57, "modifiers": 0},
        {"pressed": false, "key_code": 0x57, "modifiers": 0},
        {"pressed": true, "key_code": 0x34, "modifiers": 0},
        {"pressed": false, "key_code": 0x34, "modifiers": 0},
        {"pressed": true, "key_code": 0x0D, "modifiers": 0},
        {"pressed": false, "key_code": 0x0D, "modifiers": 0},
        {"pressed": true, "key_code": 0x20, "modifiers": 0},
        {"pressed": false, "key_code": 0x20, "modifiers": 0},
    ]
    if _key_events != expected_keys:
        _fail("unexpected virtual-key sequence: %s" % [_key_events])
        return

    var cursor_before := controls.cursor_screen_position()
    var cursor_down := InputEventScreenTouch.new()
    cursor_down.index = 7
    cursor_down.pressed = true
    cursor_down.position = safe_rect.position + safe_rect.size * Vector2(0.62, 0.34)
    if controls.cursor_handle.get_global_rect().has_point(cursor_down.position):
        _fail("full-screen cursor test unexpectedly started on the cursor")
        return
    if not controls.routes_pointer(cursor_down):
        _fail("cursor press was not captured")
        return
    var cursor_drag := InputEventScreenDrag.new()
    cursor_drag.index = 7
    cursor_drag.relative = Vector2(31, -24)
    cursor_drag.position = cursor_down.position + cursor_drag.relative
    if (
        not controls.routes_pointer(cursor_drag)
        or _pointer_moves.size() != 3
        or not controls.cursor_screen_position().is_equal_approx(
            cursor_before + cursor_drag.relative
        )
    ):
        _fail("full-screen cursor drag did not route a relative pointer move")
        return
    var cursor_up := InputEventScreenTouch.new()
    cursor_up.index = 7
    cursor_up.pressed = false
    cursor_up.position = cursor_drag.position
    if not controls.routes_pointer(cursor_up):
        _fail("cursor release was not captured")
        return
    if not _pointer_buttons.is_empty():
        _fail("cursor drag was misclassified as a left click")
        return

    controls.mouse_left_button.emit_signal("button_down")
    controls.mouse_left_button.emit_signal("button_up")
    controls.mouse_right_button.emit_signal("button_down")
    controls.mouse_right_button.emit_signal("button_up")
    if _pointer_buttons.size() != 4:
        _fail("mouse buttons did not produce down/up pairs")
        return
    if (
        _pointer_buttons[0].button != 0
        or _pointer_buttons[0].modifiers != 0
        or _pointer_buttons[1].button != 0
        or _pointer_buttons[1].modifiers != 0
        or _pointer_buttons[2].button != 1
        or _pointer_buttons[2].modifiers != 0x10
        or _pointer_buttons[3].button != 1
        or _pointer_buttons[3].modifiers != 0x10
    ):
        _fail("left/right mouse button contract is incorrect")
        return
    controls.scroll_up_button.emit_signal("button_down")
    controls.scroll_up_button.emit_signal("button_up")
    controls.scroll_down_button.emit_signal("button_down")
    controls.scroll_down_button.emit_signal("button_up")
    if (
        _scroll_events.size() != 2
        or _scroll_events[0].delta_y != 1.0
        or _scroll_events[1].delta_y != -1.0
    ):
        _fail("separate scroll-button directions are incorrect")
        return

    var hold_event_start := _scroll_events.size()
    controls.scroll_up_button.emit_signal("button_down")
    controls._advance_scroll_hold(
        controls._scroll_next_repeat_msec
        + GameVirtualControls.SCROLL_HOLD_REPEAT_MSEC * 2
    )
    controls.scroll_up_button.emit_signal("button_up")
    if _scroll_events.size() - hold_event_start != 4:
        _fail("holding the scroll-up button did not repeat at the expected cadence")
        return
    for index in range(hold_event_start, _scroll_events.size()):
        if _scroll_events[index].delta_y != 1.0:
            _fail("scroll-up button hold produced the wrong direction")
            return
    var released_scroll_count := _scroll_events.size()
    controls._advance_scroll_hold(
        Time.get_ticks_msec() + GameVirtualControls.SCROLL_HOLD_DELAY_MSEC * 2
    )
    if _scroll_events.size() != released_scroll_count:
        _fail("released scroll button kept repeating")
        return

    controls.a_button.emit_signal("button_down")
    controls.mouse_right_button.emit_signal("button_down")
    controls.scroll_down_button.emit_signal("button_down")
    var scroll_count_before_mode_change := _scroll_events.size()
    controls.input_mode_button.emit_signal("pressed")
    if _key_events.back() != {"pressed": false, "key_code": 0x41, "modifiers": 0}:
        _fail("changing modes did not release the held key")
        return
    if (
        _pointer_buttons.back().pressed
        or _pointer_buttons.back().button != 1
        or _pointer_buttons.back().modifiers != 0x10
    ):
        _fail("changing modes did not release the held mouse button")
        return
    controls._advance_scroll_hold(
        Time.get_ticks_msec() + GameVirtualControls.SCROLL_HOLD_DELAY_MSEC * 2
    )
    if (
        not is_zero_approx(controls._held_scroll_direction)
        or _scroll_events.size() != scroll_count_before_mode_change
    ):
        _fail("changing modes did not release the held scroll button")
        return
    controls.scroll_down_button.emit_signal("button_up")
    controls.set_input_mode(GameVirtualControls.INPUT_MODE_MOUSE)

    # Switching away while dragging must release the joystick and prevent its
    # old finger from steering hidden keys in mouse-only mode.
    dpad_down.position = dpad_home + Vector2(24.0, 0.0)
    controls.routes_pointer(dpad_down)
    controls.set_input_mode(GameVirtualControls.INPUT_MODE_MOUSE_ONLY)
    var released_key_count := _key_events.size()
    controls.routes_pointer(dpad_drag)
    controls.routes_pointer(dpad_up)
    if _key_events.size() != released_key_count or not controls._held_keys.is_empty():
        _fail("a hidden joystick kept generating keys after changing modes")
        return

    for mode in GameVirtualControls.INPUT_MODES:
        controls.set_input_mode(mode)
        controls.show_virtual_controls()
        var opened_msec := Time.get_ticks_msec()
        controls._advance_selector_visibility(opened_msec + 1000)
        if not (controls.profile_button.visible and controls.input_mode_button.visible):
            _fail("layout selector disappeared before its idle delay")
            return
        controls._advance_selector_visibility(
            opened_msec + GameVirtualControls.SELECTOR_HIDE_DELAY_MSEC + 1
        )
        controls.set_enabled(true)
        controls.layout(Vector2(844, 390), safe_rect)
        if controls.profile_button.visible or controls.input_mode_button.visible:
            _fail("layout selector did not remain hidden after idle/layout refresh")
            return
        if controls.is_touch_mode():
            for selector: Button in [controls.profile_button, controls.input_mode_button]:
                var point := selector.get_global_rect().get_center()
                for region in controls.pointer_regions():
                    if region.has_point(point):
                        _fail("native overlay still captures a hidden pad selector")
                        return
                direct_touch.position = point
                if controls.routes_pointer(direct_touch):
                    _fail("hidden pad selector still intercepts direct game touches")
                    return
        controls.menu_button.emit_signal("pressed")
        controls.virtual_controls_button.emit_signal("pressed")
        if not (controls.profile_button.visible and controls.input_mode_button.visible) or controls.input_mode() != mode:
            _fail("Control Pad did not restore the layout selector with its selected mode")
            return

    controls.set_input_mode(GameVirtualControls.INPUT_MODE_MOUSE)

    controls.a_button.emit_signal("button_down")
    controls.mouse_right_button.emit_signal("button_down")
    controls.set_enabled(false)
    if _key_events.back() != {"pressed": false, "key_code": 0x41, "modifiers": 0}:
        _fail("hiding controls did not release held key")
        return
    if (
        _pointer_buttons.back().pressed
        or _pointer_buttons.back().button != 1
        or _pointer_buttons.back().modifiers != 0x10
    ):
        _fail("hiding controls did not release held mouse button")
        return
    if controls.routes_pointer(inside):
        _fail("hidden controls still captured input")
        return

    var native_host := NativeControlsHost.new()
    var native_controls := NativeGameControls.new()
    root.add_child(native_host)
    root.add_child(native_controls)
    native_controls.setup(native_host)
    native_controls.use_external_compositor = true
    var was_rendering := RenderingServer.render_loop_enabled
    RenderingServer.render_loop_enabled = true
    native_controls.set_enabled(true)
    native_controls.set_virtual_controls(true)
    native_controls.set_exclusive_presentation(true)
    if native_controls.render_target_update_mode != SubViewport.UPDATE_ONCE:
        _fail("native controls did not request a frame when opened")
        return
    native_controls._present()
    if native_controls.render_target_update_mode != SubViewport.UPDATE_ONCE:
        _fail("native controls skipped the deferred layout frame")
        return
    native_controls._present()
    if native_controls.render_target_update_mode != SubViewport.UPDATE_DISABLED or RenderingServer.render_loop_enabled:
        _fail("native controls kept rendering after layout settled")
        return
    native_controls.controls._advance_selector_visibility(
        Time.get_ticks_msec() + GameVirtualControls.SELECTOR_HIDE_DELAY_MSEC + 1
    )
    if not RenderingServer.render_loop_enabled:
        _fail("idle selector change did not wake the hidden viewport")
        return
    if native_controls.controls.profile_button.visible or native_controls.controls.input_mode_button.visible or native_controls.render_target_update_mode != SubViewport.UPDATE_ONCE:
        _fail("layout selector idle hiding did not invalidate the native game overlay")
        return
    native_controls._present()
    native_controls._present()
    native_controls.free()
    if not RenderingServer.render_loop_enabled:
        _fail("tearing down the native overlay left the library renderer disabled")
        return
    RenderingServer.render_loop_enabled = was_rendering
    native_host.free()

    print("game_virtual_controls_test: PASS")
    quit(0)

func _fail(message: String) -> void:
    push_error("game_virtual_controls_test: %s" % message)
    quit(1)
