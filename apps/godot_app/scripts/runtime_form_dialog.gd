extends RefCounted

# The provider supplies the game's native dialog labels, control types and
# layout. The host supplies platform widgets and returns their edited values.
const SlotList = preload("res://scripts/runtime_form_slot_list.gd")
var slot_list: SlotList
var preview: TextureRect
var preview_slot := -1
var labels: Dictionary = {}
signal preview_requested(slot: int)

var controls: Dictionary = {}
var buttons: Dictionary = {}
var pages: Dictionary = {}
var defaults: Dictionary = {}
var tabs: TabBar
var completed: bool = false
var callback: Callable

static func valid(specification: Dictionary) -> bool:
    for dimension in ["width", "height"]:
        var value: Variant = specification.get(dimension)
        if not (value is int or value is float) or not is_finite(float(value)) or float(value) <= 0 or float(value) > 4096:
            return false
    var items: Variant = specification.get("items")
    if not items is Array or items.is_empty() or items.size() > 256:
        return false
    var ids := {}
    var has_button := false
    for item in items:
        if not item is Dictionary:
            return false
        var kind := String(item.get("kind", ""))
        if kind not in ["label", "button", "select", "multiline", "check", "radio", "slider", "tabs", "slot_list", "preview"]:
            return false
        var rectangle: Variant = item.get("rect")
        if not rectangle is Array or rectangle.size() != 4:
            return false
        for coordinate in rectangle:
            if not (coordinate is int or coordinate is float) or not is_finite(float(coordinate)) or float(coordinate) < 0 or float(coordinate) > 4096:
                return false
        if rectangle[2] <= 0 or rectangle[3] <= 0:
            return false
        var id := String(item.get("id", ""))
        if kind != "label":
            if id.is_empty() or ids.has(id):
                return false
            ids[id] = true
        if kind == "button":
            has_button = true
        if kind in ["select", "tabs"]:
            var options: Variant = item.get("options")
            var selected := int(item.get("selected", -1))
            if not options is Array or options.is_empty() or options.size() > 4096 or selected < 0 or selected >= options.size():
                return false
        if kind == "slot_list":
            if not item.get("columns") is Array or not item.get("widths") is Array or not item.get("rows") is Array:
                return false
            if item.columns.is_empty() or item.columns.size() > 16 or item.widths.size() != item.columns.size() or item.rows.size() > 32:
                return false
            for group in item.rows:
                if not group is Array or group.size() > 100:
                    return false
                for row in group:
                    if not row is Dictionary or not row.get("cells") is Array or row.cells.size() != item.columns.size():
                        return false
        if kind == "slider" and float(item.get("max", 0)) <= 0:
            return false
        if not item.get("text", "") is String or String(item.get("text", "")).length() > 16384:
            return false
        if kind == "multiline" and (not item.get("value", "") is String or String(item.get("value", "")).length() > 16384):
            return false
    return has_button

func build(parent: Control, specification: Dictionary, on_complete: Callable) -> void:
    assert(valid(specification))
    callback = on_complete
    var box := VBoxContainer.new()
    box.add_theme_constant_override("separation", 16)
    parent.add_child(box)
    var title := Label.new()
    title.text = String(specification.get("title", ""))
    title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    title.add_theme_font_size_override("font_size", 24)
    box.add_child(title)
    var area := Control.new()
    area.name = "NativeDialogControls"
    area.size_flags_vertical = Control.SIZE_EXPAND_FILL
    area.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    box.add_child(area)
    var source_size := Vector2(float(specification.get("width", 1)), float(specification.get("height", 1)))
    var layout: Array[Dictionary] = []
    var radio_groups := {}
    for raw in specification.get("items", []):
        var item: Dictionary = raw
        var id := String(item.get("id", ""))
        var kind := String(item.get("kind", ""))
        var widget: Control
        if kind == "label":
            var label := Label.new()
            label.text = String(item.get("text", ""))
            labels[id] = label
            widget = label
        elif kind == "button":
            var button := Button.new()
            button.text = String(item.get("text", ""))
            if item.get("action", "") == "defaults":
                button.pressed.connect(reset_page)
            else:
                button.pressed.connect(submit.bind(id))
            buttons[id] = button
            widget = button
        elif kind == "select":
            var choice := OptionButton.new()
            for option in item.get("options", []):
                choice.add_item(String(option))
            choice.select(int(item.get("selected", 0)))
            controls[id] = choice
            widget = choice
        elif kind == "slot_list":
            var tree := SlotList.new()
            tree.configure(item)
            tree.slot_selected.connect(_select_slot)
            tree.item_activated.connect(func() -> void: submit("1"))
            controls[id] = tree
            slot_list = tree
            widget = tree
        elif kind == "preview":
            preview = TextureRect.new()
            preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
            preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
            widget = preview
        elif kind == "tabs":
            tabs = TabBar.new()
            for option in item.options:
                tabs.add_tab(String(option))
            tabs.current_tab = int(item.get("selected", 0))
            tabs.tab_changed.connect(refresh_page)
            controls[id] = tabs
            widget = tabs
        elif kind == "slider":
            var slider := HSlider.new()
            slider.max_value = float(item.max)
            slider.step = 1
            slider.value = float(item.get("value", 0))
            controls[id] = slider
            widget = slider
        elif kind in ["check", "radio"]:
            var toggle := CheckBox.new()
            toggle.text = String(item.get("text", ""))
            if kind == "radio":
                var group := String(item.get("group", ""))
                if not radio_groups.has(group):
                    radio_groups[group] = ButtonGroup.new()
                toggle.button_group = radio_groups[group]
            toggle.button_pressed = bool(item.get("value", false))
            controls[id] = toggle
            widget = toggle
        elif kind == "multiline":
            var input := TextEdit.new()
            input.text = String(item.get("value", ""))
            input.wrap_mode = TextEdit.LINE_WRAPPING_BOUNDARY
            controls[id] = input
            widget = input
        else:
            push_error("Unsupported runtime form control: " + kind)
            continue
        widget.name = "NativeControl_" + id
        widget.add_theme_font_size_override("font_size", 18)
        area.add_child(widget)
        if item.has("page"):
            pages[widget] = int(item.page)
        if item.has("default"):
            defaults[id] = item.default
        var rectangle: Array = item.get("rect", [0, 0, 1, 1])
        # Native combo-box height includes its open list. Its closed height
        # matches a normal button; the platform owns the popup list.
        var height := minf(float(rectangle[3]), 14.0) if kind == "select" else float(rectangle[3])
        layout.append({"widget": widget, "rect": Rect2(float(rectangle[0]), float(rectangle[1]), float(rectangle[2]), height)})
    var arrange := func() -> void:
        var scale := minf(area.size.x / maxf(1, source_size.x), area.size.y / maxf(1, source_size.y))
        var origin := (area.size - source_size * scale) * 0.5
        for entry in layout:
            var rectangle: Rect2 = entry.rect
            var widget: Control = entry.widget
            widget.position = origin + rectangle.position * scale
            widget.size = rectangle.size * scale
    area.resized.connect(arrange)
    arrange.call()
    if tabs != null:
        refresh_page(tabs.current_tab)
    if not controls.is_empty():
        controls.values()[0].call_deferred("grab_focus")

func values() -> Dictionary:
    var result: Dictionary = {}
    for id in controls:
        var widget: Control = controls[id]
        if widget is OptionButton:
            result[id] = widget.selected
        elif widget is SlotList:
            result[id] = widget.selection_index()
        elif widget is TextEdit:
            result[id] = widget.text
        elif widget is TabBar:
            result[id] = widget.current_tab
        elif widget is Range:
            result[id] = int(widget.value)
        elif widget is CheckBox:
            result[id] = widget.button_pressed
    return result

func set_values(edits: Dictionary) -> bool:
    # Validate the complete edit before changing any control.
    for id in edits:
        if not controls.has(id):
            return false
        var widget: Control = controls[id]
        if widget is OptionButton:
            if not (edits[id] is int or edits[id] is float):
                return false
            var selected := int(edits[id])
            if selected < 0 or selected >= widget.item_count:
                return false
        elif widget is SlotList:
            if not (edits[id] is int or edits[id] is float) or int(edits[id]) < 0 or int(edits[id]) >= 10:
                return false
        elif widget is TextEdit and (not edits[id] is String or edits[id].length() > 16384):
            return false
        elif widget is CheckBox and not edits[id] is bool:
            return false
        elif widget is TabBar or widget is Range:
            if not (edits[id] is int or edits[id] is float):
                return false
            var maximum: float = widget.tab_count - 1 if widget is TabBar else widget.max_value
            if not is_finite(float(edits[id])) or float(edits[id]) < 0 or float(edits[id]) > maximum:
                return false
    for id in edits:
        var widget: Control = controls[id]
        if widget is OptionButton:
            widget.select(int(edits[id]))
        elif widget is SlotList:
            widget.select_row(int(edits[id]))
        elif widget is TextEdit:
            widget.text = String(edits[id])
        elif widget is TabBar:
            widget.current_tab = int(edits[id])
        elif widget is Range:
            widget.value = float(edits[id])
        elif widget is CheckBox:
            widget.button_pressed = bool(edits[id])
    return true

func _select_slot(row: Dictionary) -> void:
    preview_slot = int(row.get("slot", -1))
    if preview != null:
        preview.texture = null
    if buttons.has("1"):
        buttons["1"].disabled = not bool(row.get("selectable", false))
    for id in ["1057", "1050", "1049"]:
        if labels.has(id):
            var column := ["1057", "1050", "1049"].find(id) + 1
            labels[id].text = String(row.cells[column]) if row.has("cells") else ""
    if preview_slot >= 0 and row.has("cells") and not String(row.cells[3]).is_empty():
        preview_requested.emit(preview_slot)

func update_preview(slot: int, png: String) -> void:
    if preview == null or slot != preview_slot or png.is_empty():
        return
    var image := Image.new()
    if image.load_png_from_buffer(png.hex_decode()) == OK:
        preview.texture = ImageTexture.create_from_image(image)

func refresh_page(selected: int) -> void:
    if slot_list != null:
        slot_list.show_page(selected)
    for widget in pages:
        widget.visible = pages[widget] == selected

func reset_page() -> void:
    var edits := {}
    for id in defaults:
        if tabs == null or pages.get(controls[id], -1) == tabs.current_tab:
            edits[id] = defaults[id]
    set_values(edits)

func submit(id: String) -> void:
    if completed or not buttons.has(id) or buttons[id].disabled:
        return
    completed = true
    callback.call({"result": id, "values": values()})

func cancel() -> void:
    # IDCANCEL is the native dialog's cancellation result.
    if buttons.has("2"):
        submit("2")
