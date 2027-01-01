extends RefCounted

# Values match the host viewport's existing layout modes.
const ASPECT_MODES := {"stretch": 0, "contain": 1, "native": 2, "cover": 3}

var aspect_mode := 1
var original_window_mode := -1
var original_window_size := Vector2i.ZERO
var original_on_top := -1
var original_borderless := -1

func apply(operation: String, argument: String, window, allow_window_change: bool) -> bool:
    if operation == "runtime_aspect_mode":
        if ASPECT_MODES.has(argument):
            aspect_mode = ASPECT_MODES[argument]
        return true
    if operation == "runtime_window_mode":
        if allow_window_change and argument in ["fullscreen", "windowed", "minimized"]:
            if original_window_mode < 0:
                original_window_mode = window.mode
            match argument:
                "fullscreen": window.mode = Window.MODE_FULLSCREEN
                "windowed": window.mode = Window.MODE_WINDOWED
                "minimized": window.mode = Window.MODE_MINIMIZED
        return true
    if operation == "runtime_window_size":
        if allow_window_change and window.mode == Window.MODE_WINDOWED:
            var parts := argument.split("x")
            if parts.size() == 2 and parts[0].is_valid_int() and parts[1].is_valid_int():
                var requested := Vector2i(int(parts[0]), int(parts[1]))
                if requested.x >= 320 and requested.x <= 4096 and requested.y >= 200 and requested.y <= 2160:
                    if original_window_size == Vector2i.ZERO:
                        original_window_size = window.size
                    window.size = requested
        return true
    if operation == "runtime_window_borderless":
        if allow_window_change and argument in ["0", "1"]:
            if original_borderless < 0:
                original_borderless = int(window.borderless)
            window.borderless = argument == "1"
        return true
    if operation == "runtime_window_on_top":
        if allow_window_change and argument in ["0", "1"]:
            if original_on_top < 0:
                original_on_top = int(window.always_on_top)
            window.always_on_top = argument == "1"
        return true
    return false

func reset(window) -> void:
    if original_window_size != Vector2i.ZERO:
        if original_window_mode >= 0 and window.mode != Window.MODE_WINDOWED:
            window.mode = Window.MODE_WINDOWED
        window.size = original_window_size
        original_window_size = Vector2i.ZERO
    if original_window_mode >= 0:
        window.mode = original_window_mode
    original_window_mode = -1
    if original_borderless >= 0:
        window.borderless = original_borderless != 0
    original_borderless = -1
    if original_on_top >= 0:
        window.always_on_top = original_on_top != 0
    original_on_top = -1
    aspect_mode = 1
