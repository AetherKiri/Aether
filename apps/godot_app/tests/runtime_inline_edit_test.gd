extends SceneTree

const Edit := preload("res://scripts/runtime_inline_edit.gd")
var submissions: Array = []

func _initialize() -> void:
    _run.call_deferred()

func _new_field(values: Dictionary):
    assert(Edit.valid(values))
    var field := Edit.new()
    root.add_child(field)
    field.configure(values)
    field.arrange(func(p: Vector2): return p * 0.5 + Vector2(30, 100))
    field.finished.connect(func(ok: bool, text: String) -> void: submissions.append([ok, text]))
    field.grab_focus()
    return field

func _run() -> void:
    var values := {
        "inline": "1", "text_field": "1", "font_size": "28", "foreground": "0",
        "background": "16777215", "maximum_characters": "5", "initial_text": "甲+乙丙",
        "x": "120", "y": "100", "width": "250", "height": "48", "byte_limit": "gbk",
    }
    assert(not Edit.valid({}))
    assert(not Edit.valid(values.merged({"width": "0"}, true)))
    assert(not Edit.valid(values.merged({"inline": "0"}, true)))
    var field: LineEdit = _new_field(values)
    await process_frame
    assert(field.has_focus() and field.text == "甲+乙")
    assert(field.get_global_rect() == Rect2(90, 150, 125, 24))
    assert(field.get_theme_font_size("font_size") * field.scale.y == 14)
    assert(field.get_theme_color("font_color") == Color.BLACK)
    assert(field.get_theme_stylebox("normal").bg_color == Color.WHITE)
    var press := InputEventMouseButton.new()
    press.button_index = MOUSE_BUTTON_LEFT
    press.pressed = true
    press.position = Vector2(115, 160)
    assert(field.routes_input(press) and submissions.is_empty())
    field.text = "B&春秋"
    field.text_changed.emit(field.text)
    assert(field.text == "B&春")
    field.arrange(func(p: Vector2): return p)
    assert(field.get_global_rect() == Rect2(120, 100, 250, 48))
    var touch := InputEventScreenTouch.new()
    touch.pressed = true
    touch.position = Vector2(720, 410)
    assert(not field.routes_input(touch))
    assert(submissions == [[true, "B&春"]])
    field.text_submitted.emit(field.text)
    assert(submissions.size() == 1)
    await process_frame
    assert(not is_instance_valid(field))
    field = _new_field(values.merged({"initial_text": "ｶﾅ冬X", "byte_limit": "sjis"}, true))
    assert(field.text == "ｶﾅ冬X")
    field.text_submitted.emit(field.text)
    assert(submissions.back() == [true, "ｶﾅ冬X"])
    field = _new_field(values)
    var escape := InputEventKey.new()
    escape.pressed = true
    escape.keycode = KEY_ESCAPE
    assert(field.routes_input(escape))
    assert(submissions.size() == 3 and submissions.back()[0] == false)
    await process_frame
    print("runtime_inline_edit_test PASS")
    quit()
