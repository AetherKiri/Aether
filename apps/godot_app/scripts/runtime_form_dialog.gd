extends RefCounted

# The provider supplies the game's native dialog labels, control types and
# layout. The host supplies platform widgets and returns their edited values.
const SlotList = preload("res://scripts/runtime_form_slot_list.gd")
var slot_list: SlotList
var preview: TextureRect
var preview_slot := -1
var labels: Dictionary = {}
signal preview_requested(slot: int)
signal event_requested(data: Dictionary)

var controls: Dictionary = {}
var buttons: Dictionary = {}
var pages: Dictionary = {}
var defaults: Dictionary = {}
var tabs: TabBar
var completed: bool = false
var callback: Callable
var confirmation: ConfirmationDialog
var _actions: Dictionary = {}
var _applying := false
var _sample_tween: Tween
var _scroll: ScrollContainer

static func _positive_integer(value: Variant, maximum: int) -> bool:
    # JSON numbers arrive as floats even when the provider wrote an integer.
    return (value is int or value is float) and value >= 1 and value <= maximum and value == int(value)

static func _valid_image(item: Dictionary) -> bool:
    if not _positive_integer(item.get("image_width"), 512) or not _positive_integer(item.get("image_height"), 512):
        return false
    var data: Variant = item.get("rgba_hex")
    return data is String and data.length() == int(item.image_width) * int(item.image_height) * 8 \
        and data[0] not in ["+", "-"] and data.is_valid_hex_number(false)

static func valid(specification: Dictionary) -> bool:
    if not specification.get("fit_controls", false) is bool or not specification.get("scroll_pages", false) is bool:
        return false
    for dimension in ["width", "height"]:
        var value: Variant = specification.get(dimension)
        if not (value is int or value is float) or not is_finite(float(value)) or float(value) <= 0 or float(value) > 4096:
            return false
    var items: Variant = specification.get("items")
    if not items is Array or items.is_empty() or items.size() > 256:
        return false
    var ids := {}
    var label_pages := {}
    var has_button := false
    for item in items:
        if not item is Dictionary:
            return false
        var kind := String(item.get("kind", ""))
        if kind not in ["label", "button", "select", "multiline", "check", "radio", "slider", "tabs", "slot_list", "preview", "image"]:
            return false
        if kind == "image" and not _valid_image(item):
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
        if kind == "label":
            label_pages[id] = item.get("page", -1)
        else:
            if id.is_empty() or ids.has(id):
                return false
            ids[id] = kind
        if not item.get("enabled", true) is bool or not item.get("live", false) is bool:
            return false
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
    # A provider may place a slider or checkbox after the control that uses it.
    for item in items:
        if item.has("disabled_when") and ids.get(item.disabled_when) != "check":
            return false
        if item.kind == "label" and item.has("host_info") and item.host_info not in ["cpu", "memory", "architecture", "os", "gpu", "cores"]:
            return false
        if item.kind == "label" and item.has("slider_id"):
            if ids.get(item.slider_id) != "slider" or item.get("unit", "ms") not in ["s", "ms"]:
                return false
            for key in ["factor", "offset"]:
                var number: Variant = item.get(key, 0)
                if not (number is int or number is float) or not is_finite(float(number)) or absf(float(number)) > 1000000:
                    return false
        if item.kind == "button" and item.get("action") == "sample":
            if ids.get(item.get("speed_id")) != "slider" or label_pages.get(item.get("target")) != item.get("page", -1):
                return false
            if not item.get("sample") is String or item.sample.is_empty() or item.sample.length() > 4096:
                return false
            if not _positive_integer(item.get("iterations", 1), 65535) or not _positive_integer(item.get("divisor", 1), 65535):
                return false
        if item.has("confirm") and (not item.confirm is String or item.confirm.strip_edges().is_empty() or item.confirm.length() > 4096):
            return false
    return has_button

static func _host_info(key: String) -> String:
    match key:
        "cpu":
            var model := OS.get_processor_name().strip_edges()
            return model if not model.is_empty() else "%d × %s" % [OS.get_processor_count(), Engine.get_architecture_name()]
        "memory":
            var physical := int(OS.get_memory_info().get("physical", 0))
            return String.humanize_size(physical) if physical > 0 else "—"
        "architecture":
            return Engine.get_architecture_name()
        "os":
            return (OS.get_name() + " " + OS.get_version()).strip_edges()
        "gpu":
            var gpu := RenderingServer.get_video_adapter_name().strip_edges()
            return gpu if not gpu.is_empty() else "—"
        "cores":
            return str(OS.get_processor_count())
    return ""

static func _set_disabled(disabled: bool, widget: Control) -> void:
    if widget is BaseButton:
        widget.disabled = disabled
    elif widget is Slider or widget is TextEdit:
        widget.editable = not disabled
    elif widget is TabBar:
        for index in widget.tab_count:
            widget.set_tab_disabled(index, disabled)
    elif widget is Tree:
        widget.mouse_filter = Control.MOUSE_FILTER_IGNORE if disabled else Control.MOUSE_FILTER_STOP
        widget.focus_mode = Control.FOCUS_NONE if disabled else Control.FOCUS_ALL
    else:
        widget.self_modulate.a = 0.5 if disabled else 1.0

static func _show_wait(value: float, label: Label, item: Dictionary) -> void:
    var ms := (100 - value) * float(item.get("factor", 1)) + float(item.get("offset", 0))
    label.text = "%.1f s" % (ms / 1000.0) if item.get("unit") == "s" else "%d ms" % roundi(ms)

func _live_change(_value: float, id: String) -> void:
    if not _applying and not completed and confirmation == null and controls[id].editable and controls[id].visible:
        event_requested.emit({"event": id, "values": values()})

static func _compact_buttons(area: Control) -> void:
    # The shell's large button padding otherwise determines the font scale
    # of the whole native dialog. Never edit its shared styles in place.
    var compact := Theme.new()
    var empty := StyleBoxEmpty.new()
    for state in ["normal", "hover", "pressed", "disabled", "focus"]:
        var style: StyleBox = area.get_theme_stylebox(state, "Button").duplicate()
        style.content_margin_top = 1
        style.content_margin_bottom = 1
        style.content_margin_left = 5
        style.content_margin_right = 5
        compact.set_stylebox(state, "Button", style)
        compact.set_stylebox(state, "CheckBox", style if state == "focus" else empty)
    compact.set_stylebox("hover_pressed", "CheckBox", empty)
    area.theme = compact

func _scroll_pages(area: Control, layout: Array[Dictionary], size: Vector2) -> void:
    # Common controls above/below the property pages stay outside the clip.
    var top := 0.0
    var bottom := size.y
    for entry in layout:
        if entry.widget == tabs:
            top = entry.rect.end.y
    for entry in layout:
        if not entry.item.has("page") and entry.rect.position.y >= top:
            bottom = minf(bottom, entry.rect.position.y)
    if bottom <= top:
        return
    for entry in layout:
        if entry.item.has("page") and (entry.rect.position.y < top or entry.rect.end.y > bottom):
            return
    _scroll = ScrollContainer.new()
    _scroll.name = "NativePageScroll"
    _scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
    _scroll.mouse_force_pass_scroll_events = false
    _scroll.scroll_deadzone = 6
    _scroll.follow_focus = true
    area.add_child(_scroll)
    var content := Control.new()
    content.mouse_filter = Control.MOUSE_FILTER_PASS
    content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    _scroll.add_child(content)
    for entry in layout:
        if entry.item.has("page"):
            entry.widget.reparent(content, false)
            if entry.widget is Slider:
                entry.widget.scrollable = false
            elif entry.widget is BaseButton:
                # A swipe can begin over a checkbox. Let the scroll parent
                # cancel that press if the gesture passes its drag threshold.
                entry.widget.mouse_filter = Control.MOUSE_FILTER_PASS
    var arrange := func() -> void:
        if area.size.x < 1 or area.size.y < 1:
            return
        var fixed := size.y - (bottom - top)
        var fixed_scale := minf(maxf(1.0, area.size.y / size.y), area.size.y / (fixed + 40))
        _scroll.position.y = ceilf(top * fixed_scale)
        _scroll.size = Vector2(area.size.x, floorf(area.size.y - (size.y - bottom) * fixed_scale) - _scroll.position.y)
        # Reserve room for readable rows instead of compressing a full
        # desktop property page into a phone's landscape viewport.
        var height := maxf(ceilf((bottom - top) * 1.12), _scroll.size.y)
        content.custom_minimum_size.y = height
        var width := area.size.x
        if height > _scroll.size.y:
            width -= _scroll.get_v_scroll_bar().get_combined_minimum_size().x + 4.0
        for entry in layout:
            var source: Rect2 = entry.rect
            var widget: Control = entry.widget
            var ratio := Vector2(area.size.x / size.x, fixed_scale)
            var offset := Vector2.ZERO
            if entry.item.has("page"):
                ratio = Vector2(maxf(1, width) / size.x, height / (bottom - top))
                offset.y = -top * ratio.y
            elif source.position.y >= bottom:
                offset.y = area.size.y - size.y * ratio.y
            var target := source.size * ratio
            var fit := target / widget.get_combined_minimum_size().max(Vector2.ONE)
            var zoom := minf(1.0, minf(fit.x, fit.y))
            widget.position = source.position * ratio + offset
            widget.size = target / zoom
            widget.scale = Vector2.ONE * zoom
    area.resized.connect(arrange)
    arrange.call()

func build(parent: Control, specification: Dictionary, on_complete: Callable) -> void:
    assert(valid(specification))
    callback = on_complete
    var scroll_pages: bool = specification.get("scroll_pages", false)
    var box := VBoxContainer.new()
    box.add_theme_constant_override("separation", 6 if scroll_pages else 16)
    parent.add_child(box)
    var title := Label.new()
    title.text = String(specification.get("title", ""))
    title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    title.add_theme_font_size_override("font_size", 20 if scroll_pages else 24)
    box.add_child(title)
    var area := Control.new()
    area.name = "NativeDialogControls"
    area.size_flags_vertical = Control.SIZE_EXPAND_FILL
    area.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    box.add_child(area)
    var source_size := Vector2(float(specification.get("width", 1)), float(specification.get("height", 1)))
    var layout: Array[Dictionary] = []
    var radio_groups := {}
    var fit_controls: bool = specification.get("fit_controls", false)
    if fit_controls:
        _compact_buttons(area)
    for raw in specification.get("items", []):
        var item: Dictionary = raw
        var id := String(item.get("id", ""))
        var kind := String(item.get("kind", ""))
        var widget: Control
        if kind == "label":
            var label := Label.new()
            label.text = _host_info(item.host_info) if item.has("host_info") else String(item.get("text", ""))
            if item.has("host_info") or item.has("slider_id"):
                label.clip_text = true
            labels[id] = label
            widget = label
        elif kind == "button":
            var button := Button.new()
            button.text = String(item.get("text", ""))
            if item.has("action"):
                _actions[id] = item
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
        elif kind == "image":
            var picture := TextureRect.new()
            picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
            picture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
            picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
            var image := Image.create_from_data(int(item.image_width), int(item.image_height), false,
                Image.FORMAT_RGBA8, String(item.rgba_hex).hex_decode())
            picture.texture = ImageTexture.create_from_image(image)
            widget = picture
        elif kind == "tabs":
            tabs = TabBar.new()
            if fit_controls:
                # Include every tab in the minimum width, even on a phone.
                tabs.clip_tabs = false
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
            if item.get("live", false):
                slider.value_changed.connect(_live_change.bind(id))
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
        layout.append({"widget": widget, "rect": Rect2(float(rectangle[0]), float(rectangle[1]), float(rectangle[2]), height), "item": item})
    for entry in layout:
        var item: Dictionary = entry.item
        var widget: Control = entry.widget
        if not item.get("enabled", true):
            _set_disabled(true, widget)
        elif item.has("disabled_when"):
            var source: CheckBox = controls[item.disabled_when]
            # Godot treats two connections to the same method as duplicates
            # even when bound arguments differ. A switch can own many rows.
            source.toggled.connect(func(off: bool) -> void: _set_disabled(off, widget))
            _set_disabled(source.button_pressed, widget)
        if widget is Label and item.has("slider_id"):
            var slider: Slider = controls[item.slider_id]
            slider.value_changed.connect(func(v: float) -> void: _show_wait(v, widget, item))
            _show_wait(slider.value, widget, item)
        if widget is Button and item.get("action") == "sample":
            labels[item.target].clip_text = true
    var arrange := func() -> void:
        var scale := minf(area.size.x / maxf(1, source_size.x), area.size.y / maxf(1, source_size.y))
        var origin := (area.size - source_size * scale) * 0.5
        # Control.size cannot shrink below the theme minimum. Fit all pages
        # at one scale so adjacent click areas stay separate and switching
        # tabs doesn't change the font size.
        var widget_scale := 1.0
        if fit_controls and scale > 0.0:
            for entry in layout:
                var minimum: Vector2 = entry.widget.get_combined_minimum_size()
                var target: Vector2 = entry.rect.size * scale
                if minimum.x > target.x and target.x > 0.0:
                    widget_scale = minf(widget_scale, target.x / minimum.x)
                if minimum.y > target.y and target.y > 0.0:
                    widget_scale = minf(widget_scale, target.y / minimum.y)
        for entry in layout:
            var rectangle: Rect2 = entry.rect
            var widget: Control = entry.widget
            widget.position = origin + rectangle.position * scale
            widget.size = rectangle.size * scale / widget_scale
            if fit_controls:
                widget.scale = Vector2.ONE * widget_scale
    if scroll_pages and not pages.is_empty():
        _scroll_pages(area, layout, source_size)
    if _scroll == null:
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
    _applying = true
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
    _applying = false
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
    _stop_sample()
    if _scroll != null:
        _scroll.scroll_vertical = 0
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

func _stop_sample() -> void:
    if _sample_tween != null:
        _sample_tween.kill()
        _sample_tween = null

func _sample(item: Dictionary) -> void:
    _stop_sample()
    var target: Label = labels[item.target]
    target.text = item.sample
    var count := target.get_total_character_count()
    var step_ms := floorf((100.0 - controls[item.speed_id].value) / float(item.get("divisor", 1)))
    var delay_ms := floorf(step_ms * float(item.get("iterations", count)) / maxf(1, count))
    if delay_ms <= 0 or count == 0:
        target.visible_characters = -1
        return
    target.visible_characters = 0
    _sample_tween = target.create_tween()
    _sample_tween.tween_property(target, "visible_characters", count, delay_ms * count / 1000.0)

func _request_event(id: String, prompt: String) -> void:
    if prompt.is_empty():
        event_requested.emit({"event": id, "values": values()})
        return
    var button: Button = buttons[id]
    confirmation = ConfirmationDialog.new()
    confirmation.title = button.text
    confirmation.dialog_text = prompt
    confirmation.exclusive = true
    confirmation.transient = true
    confirmation.get_label().autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    if buttons.has("1"):
        confirmation.get_ok_button().text = buttons["1"].text
    if buttons.has("2"):
        confirmation.get_cancel_button().text = buttons["2"].text
    confirmation.confirmed.connect(_finish_confirmation.bind(id))
    confirmation.canceled.connect(_finish_confirmation.bind(""))
    button.add_child(confirmation)
    confirmation.popup_centered_clamped(Vector2i(440, 160), 0.9)
    confirmation.get_cancel_button().grab_focus()

func _finish_confirmation(id: String) -> void:
    if confirmation == null:
        return
    confirmation.queue_free()
    confirmation = null
    if not id.is_empty() and not completed and not buttons[id].disabled and buttons[id].visible:
        event_requested.emit({"event": id, "values": values()})

func submit(id: String) -> void:
    if completed or confirmation != null or not buttons.has(id) or buttons[id].disabled or not buttons[id].visible:
        return
    var item: Dictionary = _actions.get(id, {})
    match item.get("action"):
        "defaults":
            reset_page()
            return
        "sample":
            _sample(item)
            return
        "event":
            _request_event(id, item.get("confirm", ""))
            return
    completed = true
    _stop_sample()
    callback.call({"result": id, "values": values()})

func cancel() -> void:
    if confirmation != null:
        _finish_confirmation("")
        return
    # IDCANCEL is the native dialog's cancellation result.
    if buttons.has("2"):
        submit("2")
