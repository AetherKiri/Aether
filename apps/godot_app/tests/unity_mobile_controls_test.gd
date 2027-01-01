extends SceneTree

const Player = preload("res://scripts/unity_player_view.gd")
const Tokens = preload("res://scripts/ui/aether_design_tokens.gd")

class Host extends Control:
    var ui_tokens = Tokens.new()
    var game_virtual_menu_enabled := true
    var game_virtual_input_mode := "mouse"
    var game_virtual_keyboard_opacity := 1.0

    func _on_game_virtual_input_mode_changed(mode: String) -> void:
        game_virtual_input_mode = mode

class MobilePlayer extends RefCounted:
    var pending := []
    var keys := []
    var buttons := []
    var button_positions: Array[Vector2] = []
    var keyboards := 0
    var density := 3.5
    var bounds := Vector2(2780, 1264) / density

    func get_overlay_metrics() -> Dictionary:
        return {"width": bounds.x, "height": bounds.y, "safe_x": 24.0,
            "safe_w": bounds.x - 48.0, "safe_h": bounds.y, "scale": density}

    func poll_overlay_events() -> Array:
        var events := pending
        pending = []
        return events

    func send_key_event(pressed: bool, code: int, _modifiers: int) -> void:
        keys.append([code, pressed])

    func send_pointer_event(kind: int, x, y, _dx, _dy, code: int, pressed: bool) -> void:
        if kind == 1:
            buttons.append([code, pressed])
            button_positions.append(Vector2(x, y))

    func show_keyboard() -> void:
        keyboards += 1

var player := Player.new()
var native := MobilePlayer.new()
var pad_requests := 0
var passed := false

func _initialize() -> void:
    call_deferred("_run")

func _touch(control: Control, phase: int, index := 0) -> void:
    var p: Vector2 = control.get_global_rect().get_center() / player.controls_viewport.view_size
    native.pending.append({"index": index, "phase": phase, "x": p.x, "y": p.y})
    player._process(0.0)

func _tap(control: Control) -> void:
    _touch(control, 0)
    _touch(control, 2)

func _run() -> void:
    _check_controls()
    quit(0 if passed else 1)

func _check_controls() -> void:
    var host := Host.new()
    root.add_child(host)
    host.add_child(player)
    player.host = host
    player.native = native
    player._setup_mobile_controls()
    player.playing = true
    player._sync_overlay_metrics()
    var controls = player.controls
    controls.virtual_controls_requested.connect(func(): pad_requests += 1)
    var overlay: SubViewport = player.controls_viewport
    assert(overlay.size == Vector2i(2780, 1264))
    assert(is_equal_approx(overlay.oversampling_override, 3.5))
    var menu_rect: Rect2 = controls.menu_button.get_global_rect()
    assert(is_equal_approx(menu_rect.end.x, native.bounds.x - 24.0))
    assert(controls.pointer_regions().has(menu_rect))
    # A density-only change must resize the texture without moving hit regions.
    native.density = 2.0
    player._sync_overlay_metrics()
    assert(overlay.size == Vector2i(1589, 722))
    assert(is_equal_approx(overlay.oversampling_override, 2.0))
    assert(controls.menu_button.get_global_rect().is_equal_approx(menu_rect))
    native.density = 3.5
    player._sync_overlay_metrics()
    assert(overlay.size == Vector2i(2780, 1264))
    _tap(controls.menu_button)
    assert(controls.is_menu_open())
    _tap(controls.keyboard_button)
    assert(native.keyboards == 1 and not controls.is_menu_open())
    _tap(controls.menu_button)
    _tap(controls.virtual_controls_button)
    assert(pad_requests == 1 and controls.is_panel_open())
    var enter: Button = controls._caps["Enter"]
    _touch(enter, 0)
    _touch(controls.mouse_left_button, 0, 1)
    _touch(enter, 2)
    assert(not enter.button_pressed and controls.mouse_left_button.button_pressed)
    _touch(controls.mouse_left_button, 3, 1)
    assert(not controls.mouse_left_button.button_pressed)
    assert(native.keys == [[13, true], [13, false]])
    assert(native.buttons == [[0, true], [0, false]])
    # Moving the trackpad must not click. A subsequent tap and the left
    # button both target the cursor, even with two edges in one poll.
    var start: Vector2 = controls.cursor_screen_position()
    native.pending = [
        {"index": 0, "phase": 0, "x": 0.5, "y": 0.3},
        {"index": 0, "phase": 1, "x": 0.6, "y": 0.3},
        {"index": 0, "phase": 2, "x": 0.6, "y": 0.3},
    ]
    player._process(0.0)
    var cursor: Vector2 = controls.cursor_screen_position()
    assert(cursor.x > start.x and native.buttons.size() == 2)
    native.pending = [
        {"index": 0, "phase": 0, "x": 0.45, "y": 0.3},
        {"index": 0, "phase": 2, "x": 0.45, "y": 0.3},
    ]
    player._process(0.0)
    _tap(controls.mouse_left_button)
    assert(native.buttons.slice(2) == [[0, true], [0, false], [0, true], [0, false]])
    for pos in native.button_positions.slice(2):
        assert(pos.is_equal_approx(cursor / player.controls_viewport.view_size))
    _tap(controls.menu_button)
    assert(controls.is_menu_open() and not controls.is_panel_open())
    host.free()
    print("Unity mobile controls tests passed")
    passed = true
