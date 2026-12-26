extends SceneTree

# Run headless with apps/godot_app as the project root.
const Surface = preload("res://scripts/unity_embedded_surface.gd")

func _initialize() -> void:
    var surface := Surface.new()
    var changes: Array[bool] = []
    surface.startup_wait_changed.connect(func(wait: bool): changes.append(wait))
    surface.frame_size = Vector2i(4, 3)
    surface.stride = 24
    surface.pixels.resize(72)
    surface.pixels.fill(255)
    surface.pixels[16] = 0 # Non-image row padding.
    surface.watch_startup(10)
    # A long first frame followed by a short fade should show no indicator.
    surface._check_startup_frame(9000)
    surface._check_startup_frame(9300)
    surface.pixels[63] = 0
    surface._check_startup_frame(9650)
    surface.pixels[63] = 255
    for now in [10000, 10300, 10600, 10900]:
        surface._check_startup_frame(now)
    # Even one changed pixel off the center must release the menu.
    surface.pixels[61] = 0
    surface._check_startup_frame(10916)
    var passed := changes == [true, false] and surface._startup_until == 0
    changes.clear()
    surface.pixels.fill(255)
    surface.stride = 16
    surface.pixels.resize(48)
    surface.watch_startup(0)
    for i in range(1, 26):
        surface._check_startup_frame(i * 30)
    passed = passed and changes.is_empty() and surface._startup_until == 0
    surface.watch_startup(0)
    for now in [250, 850, 60001]:
        surface._check_startup_frame(now)
    passed = passed and changes == [true, false]
    surface.free()
    if not passed:
        push_error("Unity startup indicator did not follow the initial frame sequence.")
    quit(0 if passed else 1)
