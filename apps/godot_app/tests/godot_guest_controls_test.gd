extends SceneTree

const Controls = preload("res://scripts/godot_guest_controls.gd")
const Layouts = preload("res://scripts/virtual_button_layout.gd")
const Tokens = preload("res://scripts/ui/aether_design_tokens.gd")

class Host extends Control:
    var ui_tokens = Tokens.new()
    var game_virtual_input_mode := Controls.INPUT_MODE_MOUSE
    var game_virtual_menu_enabled := true
    var game_virtual_keyboard_opacity := 0.7

var failed := false
var activations := 0

func _initialize() -> void:
    call_deferred("_run")

func _expect(ok: bool, message: String) -> void:
    if not ok:
        failed = true
        push_error(message)

func _touch(point: Vector2, down: bool, index := 0) -> void:
    var event := InputEventScreenTouch.new()
    event.position = root.get_screen_transform() * point
    event.index = index
    event.pressed = down
    Input.parse_input_event(event)
    Input.flush_buffered_events()

func _tap(button: Control) -> void:
    var point := button.get_global_rect().get_center()
    _touch(point, true)
    _touch(point, false)

func _run() -> void:
    Input.emulate_mouse_from_touch = true
    root.content_scale_size = Vector2i(960, 600)
    root.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
    root.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_KEEP
    var host := Host.new()
    root.add_child(host)
    var controls := Controls.new()
    host.add_child(controls)
    controls.prepare(host, Layouts.empty_book(false))
    host.process_mode = Node.PROCESS_MODE_DISABLED
    controls.start()
    # A mouse press removes the top button. The original finger must not
    # activate the newly exposed button at the same position.
    var show_help := Button.new()
    show_help.position = Vector2(290, 210)
    show_help.size = Vector2(80, 50)
    show_help.action_mode = BaseButton.ACTION_MODE_BUTTON_PRESS
    root.add_child(show_help)
    var close_help := show_help.duplicate() as Button
    root.add_child(close_help)
    close_help.pressed.connect(func():
        activations += 1
        close_help.hide())
    show_help.pressed.connect(func():
        activations += 1
        close_help.show())
    await process_frame
    _tap(close_help)
    _expect(activations == 1 and not close_help.visible, "one tap should close help exactly once")
    _tap(show_help)
    _expect(activations == 2 and close_help.visible, "a second tap should reopen help")
    _tap(controls.menu_button)
    _tap(controls.virtual_controls_button)
    _expect(controls.is_panel_open(), "the paused library must not disable the guest pad")
    var behind_cap := Button.new()
    behind_cap.position = controls.digit_buttons[0].get_global_rect().position
    behind_cap.size = controls.digit_buttons[0].size
    root.add_child(behind_cap)
    var clicks := [0]
    behind_cap.pressed.connect(func(): clicks[0] += 1)
    _tap(controls.digit_buttons[0])
    _expect(clicks[0] == 0, "touch leaked through a virtual key")
    controls._move_cursor_by(behind_cap.get_global_rect().get_center() - controls.cursor_screen_position())
    _tap(controls.mouse_left_button)
    _expect(clicks[0] == 1, "virtual mouse could not reach the game underneath a key")
    var right: Vector2 = controls.d_button.get_global_rect().get_center()
    _touch(right, true)
    _expect(Input.is_physical_key_pressed(KEY_D) and Input.is_key_pressed(KEY_D), "D-pad press lost")
    _expect(not Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT), "D-pad press leaked to the game")
    var mouse := controls.mouse_right_button.get_global_rect().get_center()
    _touch(mouse, true, 1)
    _expect(Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT), "right mouse button lost")
    _touch(mouse, false, 1)
    _touch(right, false)
    _expect(not Input.is_key_pressed(KEY_D) and not Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT), "stuck key or button")
    _tap(controls.input_mode_button)
    _expect(controls.is_touch_mode(), "could not switch to touch mode")
    _tap(close_help)
    _expect(activations == 3, "direct touch in pad mode did not reach the game")
    _touch(right, true)
    controls.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
    Input.flush_buffered_events()
    _expect(not Input.is_physical_key_pressed(KEY_D), "focus loss left a virtual key down")
    controls.stop()
    _expect(Input.emulate_mouse_from_touch, "library mouse emulation was not restored")
    _expect(not controls.visible, "guest controls remained visible on exit")
    Input.emulate_mouse_from_touch = false
    controls.start()
    _tap(show_help)
    _expect(activations == 4, "native touch should remain usable when emulation is off")
    controls.stop()
    _expect(not Input.emulate_mouse_from_touch, "exiting enabled an originally disabled setting")
    print("godot_guest_controls_test: ", "FAIL" if failed else "PASS")
    quit(1 if failed else 0)
