extends SceneTree

const Surface = preload("res://scripts/unity_embedded_surface.gd")
const PlayerView = preload("res://scripts/unity_player_view.gd")

class MobileSession extends RefCounted:
    var width := 800.0
    var measurements := 0
    var polls := 0
    var touches: Array = []

    func get_state(): return "running"
    func close(): pass
    func get_overlay_metrics():
        measurements += 1
        return {"width": width, "height": 480.0}
    func poll_overlay_events():
        polls += 1
        var events := touches
        touches = []
        return events

class Overlay extends RefCounted:
    var view_size := Vector2.ZERO
    var last_touch := Vector2.ZERO
    var exclusive := false
    func set_exclusive_presentation(active): exclusive = active
    func layout(_rect, bounds, _safe, _scale): view_size = bounds
    func set_enabled(_enabled): pass
    func routes_pointer(event): last_touch = event.position
    func invalidate(): pass
    func is_panel_open(): return false

class Shell extends Control:
    var shell_root := Control.new()
    var bg_rect := ColorRect.new()
    func _t(key): return key

var failures := 0

func _expect(ok: bool, message: String) -> void:
    if not ok:
        failures += 1
        push_error(message)

func _take_requests(client: StreamPeerTCP) -> Array[int]:
    client.poll()
    var flags: Array[int] = []
    while client.get_available_bytes() >= 32:
        var event := client.get_data(32)
        if event[0] != OK:
            break
        if event[1].decode_u32(0) == Surface.REQUEST_FRAME:
            flags.append(event[1].decode_u32(4))
    return flags

func _initialize() -> void:
    call_deferred("_run")

func _test_mobile_overlay() -> void:
    var host := Shell.new()
    root.add_child(host)
    host.add_child(host.shell_root)
    host.add_child(host.bg_rect)
    var view := PlayerView.new()
    host.add_child(view)
    view.host = host
    view.progress = ProgressBar.new()
    view.stop_button = Button.new()
    view.status = Label.new()
    view.timer = Timer.new()
    for child in [view.progress, view.stop_button, view.status, view.timer]:
        view.add_child(child)
    var session := MobileSession.new()
    view.native = session
    view.controls_viewport = Overlay.new()
    view.controls = view.controls_viewport
    view._poll()
    _expect(view.controls_viewport.exclusive, "Native presentation left the covered window drawing")
    _expect(not host.shell_root.visible and not host.bg_rect.visible, "Unity left the animated library visible")
    for i in 60:
        view._process(1.0 / 60.0)
    _expect(session.measurements == 1 and session.polls == 60, "Idle geometry checks or missing input polls")
    session.width = 900
    view._poll()
    _expect(view.controls_viewport.view_size.x == 900, "Status poll missed a resize")
    session.width = 1000
    session.touches = [{"index": 1, "phase": 0, "x": 0.5, "y": 0.5}]
    view._process(1.0 / 60.0)
    _expect(view.controls_viewport.last_touch == Vector2(500, 240), "Touch used stale coordinates after resize")
    view.close()
    _expect(not view.controls_viewport.exclusive, "Leaving Unity did not resume rendering")
    _expect(host.bg_rect.visible, "Leaving Unity did not restore the library backdrop")
    host.free()

func _run() -> void:
    _test_mobile_overlay()
    var fixture := DirAccess.create_temp("aether-unity-surface")
    var surface := Surface.new()
    root.add_child(surface)
    if fixture == null or surface.start(fixture.get_current_dir()) != OK:
        push_error("Could not start the embedded Unity surface")
        quit(1)
        return
    var endpoint := surface.endpoint
    var settings := FileAccess.get_file_as_string(endpoint).split("\n", false)
    var client := StreamPeerTCP.new()
    client.connect_to_host("127.0.0.1", settings[0].to_int())
    for attempt in 120:
        await process_frame
        client.poll()
        if client.get_status() == StreamPeerTCP.STATUS_CONNECTED:
            break
    client.put_data(settings[1].to_ascii_buffer())
    for attempt in 120:
        await process_frame
        if surface.authenticated:
            break
    _expect(surface.authenticated, "The player could not authenticate with its launch ticket")

    var frame := PackedByteArray()
    frame.resize(16 + 24)
    frame.encode_u32(0, 2)
    frame.encode_u32(4, 2)
    frame.encode_u32(8, 12)
    frame.encode_u32(12, 1)
    client.put_data(frame.slice(0, 21))
    for step in 4:
        await process_frame
    _expect(surface.image_texture == null, "A partial first frame replaced the library")
    _expect(_take_requests(client) == [1, 0], "Only the initial request should ask for prefetch")
    client.put_data(frame.slice(21))
    for attempt in 120:
        await process_frame
        if surface.image_texture != null:
            break
    _expect(surface.image_texture != null, "The first complete frame was never presented")
    _expect(_take_requests(client).is_empty(), "Completing the frame requested a duplicate")
    client.put_data(frame)
    for step in 4:
        await process_frame
    _expect(_take_requests(client) == [0], "The second frame did not replenish exactly one request")
    _expect(surface.frame_region.region == Rect2(0, 0, 2, 2), "Metal row padding was displayed as part of the game")
    surface.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
    surface.size = Vector2(100, 80)
    var click := InputEventMouseButton.new()
    click.button_index = MOUSE_BUTTON_LEFT
    click.pressed = true
    click.position = Vector2(4, 40)
    surface._gui_input(click)
    _expect(surface.pressed_buttons.is_empty(), "A click in the letterbox reached the game")
    click.position = Vector2(30, 40)
    surface._gui_input(click)
    _expect(surface.pressed_buttons.get(MOUSE_BUTTON_LEFT) == Vector2(0.25, 0.5), "Click did not map to the resized game frame")
    surface._release_input()
    _expect(surface.pressed_buttons.is_empty(), "Leaving the Aether window kept a game button pressed")
    surface._gui_input(click)
    _expect(surface.input_focused, "The first click after refocusing did not reach Unity")
    surface.close()
    _expect(not FileAccess.file_exists(endpoint), "Closing the game left an active launch ticket")
    client.disconnect_from_host()
    surface.queue_free()
    quit(0 if failures == 0 else 1)
