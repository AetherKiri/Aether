extends SceneTree

const DisplayState = preload("res://scripts/runtime_display_state.gd")

class FakeWindow:
    var mode := Window.MODE_MAXIMIZED
    var size := Vector2i(1440, 900)
    var always_on_top := false
    var borderless := false

func _initialize() -> void:
    var state = DisplayState.new()
    var window = FakeWindow.new()
    assert(state.apply("runtime_window_mode", "fullscreen", window, true))
    assert(window.mode == Window.MODE_FULLSCREEN)
    state.apply("runtime_window_mode", "windowed", window, true)
    assert(window.mode == Window.MODE_WINDOWED)
    state.apply("runtime_window_mode", "minimized", window, false)
    assert(window.mode == Window.MODE_WINDOWED)
    state.apply("runtime_window_mode", "minimized", window, true)
    assert(window.mode == Window.MODE_MINIMIZED)
    state.apply("runtime_window_mode", "windowed", window, true)
    assert(state.apply("runtime_window_size", "960x540", window, true))
    assert(window.size == Vector2i(960, 540))
    for invalid_size in ["", "500x100", "1280x720s", "40000x200", "xx"]:
        state.apply("runtime_window_size", invalid_size, window, true)
        assert(window.size == Vector2i(960, 540))
    state.apply("runtime_window_size", "1024x768", window, false)
    assert(window.size == Vector2i(960, 540))
    state.apply("runtime_window_mode", "fullscreen", window, true)
    state.apply("runtime_window_size", "1024x768", window, true)
    assert(window.size == Vector2i(960, 540))
    state.apply("runtime_window_mode", "windowed", window, true)
    for mode in DisplayState.ASPECT_MODES:
        assert(state.apply("runtime_aspect_mode", mode, window, true))
        assert(state.aspect_mode == DisplayState.ASPECT_MODES[mode])
    state.apply("runtime_window_mode", "invalid", window, true)
    assert(window.mode == Window.MODE_WINDOWED)
    assert(state.apply("runtime_window_on_top", "1", window, true))
    assert(window.always_on_top)
    state.apply("runtime_window_borderless", "1", window, false)
    assert(not window.borderless)
    assert(state.apply("runtime_window_borderless", "1", window, true))
    assert(window.borderless)
    state.reset(window)
    assert(not window.borderless)
    assert(not window.always_on_top)
    assert(window.size == Vector2i(1440, 900))
    assert(window.mode == Window.MODE_MAXIMIZED)
    assert(state.aspect_mode == 1)
    state.apply("runtime_window_mode", "fullscreen", window, false)
    assert(window.mode == Window.MODE_MAXIMIZED)
    assert(not state.apply("another_request", "", window, true))
    print("runtime display state self-test passed")
    quit(0)
