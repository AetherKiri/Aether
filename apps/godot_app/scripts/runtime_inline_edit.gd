extends LineEdit

# A child edit control lives in game coordinates. Its parent still owns
# surrounding clicks, unlike a modal text prompt.
signal finished(accepted: bool, value: String)

var bounds: Rect2
var font_pixels: int
var byte_limit: int
var double_byte_kana: bool
var completed := false

static func valid(fields: Dictionary) -> bool:
    if str(fields.get("inline", "0")) != "1" or str(fields.get("text_field", "0")) != "1":
        return false
    for key in ["x", "y", "width", "height", "font_size", "maximum_characters"]:
        if not str(fields.get(key, "")).is_valid_int() or absi(int(fields[key])) > 16384:
            return false
    return int(fields.width) > 0 and int(fields.height) > 0 \
        and int(fields.font_size) > 0 and int(fields.font_size) <= 160 \
        and int(fields.maximum_characters) > 0 and int(fields.maximum_characters) <= 1024

func configure(fields: Dictionary) -> void:
    name = "RuntimeInlineEdit"
    z_index = 4094
    bounds = Rect2(int(fields.x), int(fields.y), int(fields.width), int(fields.height))
    font_pixels = int(fields.font_size)
    byte_limit = int(fields.maximum_characters)
    double_byte_kana = str(fields.get("byte_limit", "")) != "sjis"
    var foreground := Color.hex(((int(fields.get("foreground", 0)) & 0xffffff) << 8) | 255)
    var background := StyleBoxFlat.new()
    background.bg_color = Color.hex(((int(fields.get("background", 0xffffff)) & 0xffffff) << 8) | 255)
    add_theme_stylebox_override("normal", background)
    add_theme_stylebox_override("read_only", background)
    add_theme_stylebox_override("focus", StyleBoxEmpty.new())
    add_theme_color_override("font_color", foreground)
    add_theme_color_override("caret_color", foreground)
    add_theme_constant_override("minimum_character_width", 1)
    text = _bounded(str(fields.get("initial_text", "")))
    caret_column = text.length()
    text_changed.connect(_on_changed)
    text_submitted.connect(func(_value: String) -> void: finish(true))

func arrange(map_point: Callable) -> void:
    var corner: Vector2 = map_point.call(bounds.position)
    var end: Vector2 = map_point.call(bounds.end)
    var pixels := (end - corner).max(Vector2.ONE)
    # Keep the native size before scaling. At phone resolutions the
    # default control minimum can otherwise cover buttons below the field.
    add_theme_font_size_override("font_size", font_pixels)
    position = corner
    size = bounds.size
    scale = pixels / size

func _bounded(value: String) -> String:
    var used := 0
    for i in range(value.length()):
        var cp := value.unicode_at(i)
        var single := cp < 128 or (not double_byte_kana and cp >= 0xff61 and cp <= 0xff9f)
        used += 1 if single else 2
        if used > byte_limit or cp < 32 or cp == 127:
            return value.left(i)
    return value

func _on_changed(value: String) -> void:
    var bounded := _bounded(value)
    if bounded != value:
        var column := caret_column
        text = bounded
        caret_column = mini(column, bounded.length())

func finish(accepted: bool) -> void:
    if completed:
        return
    completed = true
    if accepted and has_ime_text():
        apply_ime()
    var value := _bounded(text)
    hide()
    queue_free()
    finished.emit(accepted, value)

# Called before GUI dispatch. Return true to leave the event with the
# LineEdit. An outside press commits before the game sees that same press.
func routes_input(event: InputEvent) -> bool:
    if event is InputEventKey:
        if event.pressed and event.keycode == KEY_ESCAPE:
            if has_ime_text():
                cancel_ime()
            else:
                finish(false)
            get_viewport().set_input_as_handled()
        return true
    if event is InputEventMouseButton or event is InputEventScreenTouch:
        if event.pressed and not get_global_rect().has_point(event.position):
            finish(true)
            return false
        return true
    return event is InputEventMouseMotion or event is InputEventScreenDrag or event is InputEventPanGesture
