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
    var keyboards := 0

    func get_overlay_metrics() -> Dictionary:
        return {"width": 800.0, "height": 360.0, "safe_x": 24.0, "safe_w": 752.0, "safe_h": 360.0, "scale": 2.0}

    func poll_overlay_events() -> Array:
        var events := pending
        pending = []
        return events

    func send_key_event(pressed: bool, code: int, _modifiers: int) -> void:
        keys.append([code, pressed])

    func send_pointer_event(kind: int, _x, _y, _dx, _dy, code: int, pressed: bool) -> void:
        if kind == 1:
            buttons.append([code, pressed])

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
    assert(is_equal_approx(controls.menu_button.get_global_rect().end.x, 776.0))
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
    _tap(controls.menu_button)
    assert(controls.is_menu_open() and not controls.is_panel_open())
    host.free()
    print("Unity mobile controls tests passed")
    passed = true
