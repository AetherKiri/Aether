extends SceneTree

class MobileHost extends "res://scripts/main.gd":
    func _mobile_runtime() -> bool:
        return true

class WindowBridge extends Node:
    var ipad := false
    func is_ipad() -> bool:
        return ipad

func _initialize() -> void:
    call_deferred("_run")

func _run() -> void:
    var app := MobileHost.new()
    app.add_child(app.ui_motion)
    app.lock_landscape = false
    assert(app._should_request_game_landscape()) # Android has no UIKit bridge.
    var bridge := WindowBridge.new()
    app.add_child(bridge)
    app.mobile_window = bridge
    assert(app._should_request_game_landscape()) # iPhone
    bridge.ipad = true
    assert(not app._should_request_game_landscape())
    assert(app._begin_virtual_button_orientation() == -1)
    assert(app._game_runtime_restore_orientation(
        Vector2i(1080, 2400),
        DisplayServer.SCREEN_SENSOR
    ) == DisplayServer.SCREEN_PORTRAIT)
    assert(app._game_runtime_restore_orientation(
        Vector2i(2400, 1080),
        DisplayServer.SCREEN_SENSOR
    ) == DisplayServer.SCREEN_LANDSCAPE)
    assert(app._game_runtime_restore_orientation(
        Vector2i.ZERO,
        DisplayServer.SCREEN_SENSOR_PORTRAIT
    ) == DisplayServer.SCREEN_SENSOR_PORTRAIT)

    app.lock_landscape = true
    assert(app._should_request_game_landscape())
    assert(app._game_runtime_restore_orientation(
        Vector2i(1080, 2400),
        DisplayServer.SCREEN_SENSOR
    ) == DisplayServer.SCREEN_LANDSCAPE)

    app.lock_landscape = false
    var surface := TextureRect.new()
    surface.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
    surface.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
    var frame := PlaceholderTexture2D.new()
    frame.size = Vector2(1280, 720)
    surface.texture = frame
    root.add_child(surface)
    app.viewport = surface
    app.current_surface_size = Vector2i(1280, 720)
    app.last_texture_size = app.current_surface_size

    # A resize may be the only layout pass while the game is showing a still frame.
    for window_size in [Vector2(1152, 834), Vector2(384, 960), Vector2(1152, 834)]:
        app._layout_game_viewport(window_size)
        assert(surface.size.x == window_size.x)
        assert(surface.get_rect().get_center().is_equal_approx(window_size * 0.5))
        assert(app._map_viewport_point(window_size * 0.5).is_equal_approx(frame.size * 0.5))
    surface.free()
    app.free()
    print("MOBILE_ORIENTATION_OK")
    quit()
