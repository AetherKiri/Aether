extends SceneTree

const Probe = preload("res://scripts/runtime_regression_probe.gd")
const VirtualControls = preload("res://scripts/game_virtual_controls.gd")
const DesignTokens = preload("res://scripts/ui/aether_design_tokens.gd")
const NATIVE_COORDINATE_RUNTIMES := ["softpal", "silky", "nekosdk", "csystem", "malie", "eagls", "ats", "tmrhiro"]

class RecordingPlayer:
    extends Node
    var events: Array[Dictionary] = []
    var keys: Array = []
    var reject_keys := false
    func send_key_event(pressed: bool, code: int, modifiers: int, _unicode: int) -> int:
        keys.append([pressed, code, modifiers])
        return 1 if reject_keys else 0
    func is_initialized() -> bool:
        return true
    func get_frame_source_size() -> Vector2i:
        return Vector2i(1280, 720)
    func get_renderer_info() -> String:
        return ""
    func get_plugin_debug_info() -> String:
        return "{}"
    func send_pointer_event(kind: int, pointer: int, x: float, y: float, _dx: float, _dy: float, button: int, _modifiers: int = 0) -> int:
        events.append({"kind": kind, "pointer": pointer, "position": Vector2(x, y), "button": button, "time": Time.get_ticks_msec()})
        return 0

class TouchApp:
    extends "res://scripts/main.gd"
    var force_busy := false
    var reset_trace_counters := false
    func _ready() -> void:
        pass
    func _process(_delta: float) -> void:
        pass
    func _is_touch_platform() -> bool:
        return true
    func _is_touch_input_busy() -> bool:
        return force_busy
    func _write_probe_marker(_line: String) -> void:
        pass
    func _probe_advance(frames: int) -> bool:
        for _frame in frames:
            if reset_trace_counters:
                input_trace_forwarded = 0
                input_trace_send_failed = 0
            _flush_delayed_touch_releases()
            _flush_pending_touch_press_if_ready()
            await get_tree().process_frame
        return true

func _initialize() -> void:
    call_deferred("_run")

func _run() -> void:
    var app := TouchApp.new()
    root.add_child(app)
    # Probe.advance observes the shell before deciding whether to tick the
    # runtime. Populate the controls omitted by this fixture's empty _ready.
    app.shell_root = Control.new()
    app.home_view = Control.new()
    app.game_view = Control.new()
    app.add_child(app.shell_root)
    app.add_child(app.home_view)
    app.add_child(app.game_view)
    app.shell_root.visible = false
    var player := RecordingPlayer.new()
    app.add_child(player)
    app.player = player
    app.active_runtime_kind = "luca"
    app.present_hold_frames = 1
    app._hold_next_present_after_input(1, true)
    assert(app.present_hold_frames == 0)
    assert(app._map_mouse_button(MOUSE_BUTTON_XBUTTON1) == 3)
    assert(app._map_mouse_button(MOUSE_BUTTON_XBUTTON2) == 4)
    app.active_runtime_kind = "softpal"
    app._hold_next_present_after_input(1, true)
    assert(app.present_hold_frames == 1)
    assert(app._map_mouse_button(MOUSE_BUTTON_LEFT) == 0)
    app.present_hold_frames = 0
    var surface := TextureRect.new()
    surface.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    surface.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
    var texture := PlaceholderTexture2D.new()
    texture.size = Vector2(1920, 1080)
    surface.texture = texture
    app.add_child(surface)
    surface.position = Vector2(40, 30)
    surface.size = Vector2(800, 600)
    app.viewport = surface
    app.active_runtime_kind = "softpal"
    app.current_surface_size = Vector2i(1920, 1080)
    app.last_texture_size = Vector2i(1920, 1080)
    app.last_source_texture_size = Vector2i(1280, 720)
    var directory := "user://regressions/touch-test-%d" % Time.get_ticks_usec()
    DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(directory))
    var probe = Probe.new(app, {"writable_root": directory})

    # An enhanced texture and letterboxing must still hit the native frame's
    # right-side control, and a short tap must retain its mobile press pulse.
    for runtime: String in NATIVE_COORDINATE_RUNTIMES:
        app.active_runtime_kind = runtime
        player.events.clear()
        assert(await probe.tap({"x": 1200, "y": 300}, runtime + "-short-touch"), runtime)
        _check_edges(player.events, app, 100000)
        assert(player.events[2].time - player.events[1].time >= app.TOUCH_CLICK_HOLD_MS)
        assert(app.delayed_touch_releases.is_empty())
    app.active_runtime_kind = "softpal"

    player.events.clear()
    app.reset_trace_counters = true
    assert(await probe.tap({"x": 1200, "y": 300, "hold_frames": 0}, "same-frame-touch"))
    _check_edges(player.events, app, 100000)
    assert(app.delayed_touch_releases.is_empty())
    app.reset_trace_counters = false

    # A stationary hold is dispatched before release; it must not be turned
    # into a second tap or leave the native button held afterwards.
    player.events.clear()
    assert(await probe.tap({"x": 1200, "y": 300, "hold_frames": 40, "touch_index": 1}, "held-touch"))
    _check_edges(player.events, app, 100001)
    assert(player.events[2].time - player.events[1].time > 0)
    assert(app.active_touch_points.is_empty())

    player.events.clear()
    assert(probe.two_finger_tap({"x": 1200, "y": 300}, "two-finger-return"))
    _check_edges(player.events, app, app.TOUCH_SECONDARY_POINTER_ID)
    assert(player.events[1].button == 1 and player.events[2].button == 1)
    assert(app.active_touch_points.is_empty())
    assert(app.suppressed_touch_points.is_empty())
    assert(app.pending_touch_index == -1)

    # A consumed gesture cannot be reported as a successful button click.
    player.events.clear()
    app.touch_secondary_quarantine_until_msec = Time.get_ticks_msec() + 1000
    assert(not await probe.tap({"x": 1200, "y": 300}, "suppressed-touch"))
    assert(player.events.is_empty())
    assert(probe.report.back().reason == "touch not forwarded")
    player.events.clear()
    app.force_busy = true
    assert(not probe.two_finger_tap({"x": 1200, "y": 300}, "suppressed-gesture"))
    assert(player.events.is_empty())
    assert(probe.report.back().reason == "gesture not forwarded")

    # Mouse mode uses relative touchpad motion and generates both native
    # button edges on finger release, even when the finger is held for frames.
    app.force_busy = false
    app.game_running = true
    app.cached_startup_state = app.STARTUP_SUCCEEDED
    var controls := VirtualControls.new()
    app.add_child(controls)
    controls.setup(DesignTokens.new())
    controls.layout(Vector2(1000, 750), Rect2(0, 0, 1000, 750))
    app.game_virtual_controls = controls
    controls.key_event_requested.connect(app._on_game_virtual_key_event)
    controls.pointer_move_requested.connect(app._on_game_virtual_pointer_move)
    controls.pointer_button_requested.connect(app._on_game_virtual_pointer_button)
    player.events.clear()
    assert(await probe.virtual_mouse_click({"x": 1200, "y": 300, "hold_frames": 3}, "mouse-mode-trackpad"))
    var edges: Array[Dictionary] = []
    for event in player.events:
        assert(event.pointer == app.VIRTUAL_CONTROLS_POINTER_ID)
        if event.kind != app.POINTER_MOVE:
            edges.append(event)
    assert(edges.size() == 2)
    assert(edges[0].kind == app.POINTER_DOWN and edges[1].kind == app.POINTER_UP)
    assert(edges[0].position.distance_to(Vector2(1200, 300)) <= 1.0)
    assert(edges[1].position.distance_to(Vector2(1200, 300)) <= 1.0)
    assert(probe.report.back().mode == "Mode: Mouse")
    assert(probe.report.back().drags > 0)
    assert(probe.report.back().edges[0].frame == probe.report.back().edges[1].frame)

    # Exercise the other side of the letterboxed presentation after switching
    # runtimes. The virtual cursor must also use native game pixels.
    for runtime: String in NATIVE_COORDINATE_RUNTIMES:
        app.active_runtime_kind = runtime
        player.events.clear()
        player.keys.clear()
        assert(await probe.virtual_key({"control": "enter_button"}, runtime + "-enter"), runtime)
        assert(await probe.virtual_key({"control": "control_button"}, runtime + "-ctrl"), runtime)
        assert(player.keys == [[true, 13, 0], [false, 13, 0], [true, 17, 4], [false, 17, 0]], runtime)
        assert(await probe.virtual_mouse_click({"x": 80, "y": 420}, runtime + "-virtual"), runtime)
        var buttons := player.events.filter(func(e): return e.kind != app.POINTER_MOVE)
        assert(buttons.size() == 2, runtime)
        assert(buttons[0].kind == app.POINTER_DOWN and buttons[1].kind == app.POINTER_UP)
        for event in buttons:
            assert(event.pointer == app.VIRTUAL_CONTROLS_POINTER_ID)
            assert(event.position.distance_to(Vector2(80, 420)) <= 1.0, runtime)
    player.reject_keys = true
    assert(not await probe.virtual_key({"control": "enter_button"}, "failed-key"))
    assert(probe.report.back().reason == "virtual key not forwarded")
    assert(controls._held_keys.is_empty())

    # A trackpad swipe inside the iPhone safe area must reach the last row of
    # the full-height KiriKiri surface. A subsequent tap must hit that same row.
    app.active_runtime_kind = app.RUNTIME_KIRIKIRI
    surface.position = Vector2(115, 0)
    surface.size = Vector2(1048, 590)
    controls.layout(Vector2(1278, 590), Rect2(88.5, 0, 1101, 558.5))
    controls._move_cursor_by(Vector2(639, 295) - controls.cursor_screen_position())
    player.events.clear()
    var touch := InputEventScreenTouch.new()
    touch.position = Vector2(600, 120)
    touch.pressed = true
    assert(controls.routes_pointer(touch))
    var drag := InputEventScreenDrag.new()
    drag.position = Vector2(600, 525)
    drag.relative = drag.position - touch.position
    assert(controls.routes_pointer(drag))
    touch.position = drag.position
    touch.pressed = false
    assert(controls.routes_pointer(touch))
    touch.pressed = true
    assert(controls.routes_pointer(touch))
    touch.pressed = false
    assert(controls.routes_pointer(touch))
    _check_edges(player.events, app, app.VIRTUAL_CONTROLS_POINTER_ID, Vector2(960, 1079))

    player.events.clear()
    app.app_lifecycle_paused = true
    assert(not await probe.virtual_mouse_click({"x": 200, "y": 300}, "paused-mouse-mode"))
    assert(player.events.is_empty())

    DirAccess.remove_absolute(ProjectSettings.globalize_path(directory.path_join("regression-result.json")))
    DirAccess.remove_absolute(ProjectSettings.globalize_path(directory))
    app.ui_motion.free()
    app.free()
    print("Runtime regression touch, virtual Mouse-mode routing and suppression checks passed")
    quit(0)

func _check_edges(events: Array[Dictionary], app: Node, pointer: int, expected := Vector2(1200, 300)) -> void:
    assert(events.size() == 3)
    assert(events[0].kind == app.POINTER_MOVE)
    assert(events[1].kind == app.POINTER_DOWN)
    assert(events[2].kind == app.POINTER_UP)
    for event in events:
        assert(event.pointer == pointer)
        assert(event.position.is_equal_approx(expected))
