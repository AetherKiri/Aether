extends SceneTree

const Form = preload("res://scripts/runtime_form_dialog.gd")
var responses: Array = []
var events: Array = []

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    var panel := PanelContainer.new()
    panel.size = Vector2(900, 430)
    root.add_child(panel)
    assert(not Form.valid({}))
    assert(not Form.valid({"width": 1, "height": 1, "items": [{"kind": "button", "id": "ok", "rect": [0, 0]}]}))
    var form := Form.new()
    form.build(panel, {
        "title": "Native fixture", "width": 300, "height": 100,
        "items": [
            {"kind": "label", "id": "label", "text": "Name", "rect": [5, 5, 35, 10]},
            {"kind": "select", "id": "name", "options": ["Alpha", "Beta"], "selected": 0, "rect": [45, 5, 65, 80]},
            {"kind": "multiline", "id": "body", "value": "Original", "rect": [5, 30, 290, 40]},
            {"kind": "button", "id": "1", "text": "OK", "rect": [180, 78, 50, 15]},
            {"kind": "button", "id": "2", "text": "Cancel", "rect": [240, 78, 50, 15]},
        ],
    }, func(value: Dictionary) -> void: responses.append(value))
    await process_frame
    await process_frame
    assert(form.values() == {"name": 0, "body": "Original"})
    assert(not form.set_values({"missing": "ignored"}))
    assert(not form.set_values({"name": 2}))
    assert(not form.set_values({"body": "Should stay original", "name": 2}))
    assert(form.values().body == "Original")
    assert(form.set_values({"name": 1, "body": "第一行\nSecond & <third>"}))
    assert(form.controls.name.size.y < form.controls.body.size.y)
    for widget in form.controls.values():
        assert(widget.position.x >= 0 and widget.position.y >= 0)
        assert(widget.get_rect().end.x <= widget.get_parent().size.x)
        assert(widget.get_rect().end.y <= widget.get_parent().size.y)
    form.buttons["1"].pressed.emit()
    form.buttons["2"].pressed.emit()
    assert(responses.size() == 1)
    assert(responses[0] == {"result": "1", "values": {"name": 1, "body": "第一行\nSecond & <third>"}})
    panel.free()
    panel = PanelContainer.new()
    root.add_child(panel)
    form = Form.new()
    form.build(panel, {"width": 250, "height": 100, "items": [
        {"id": "tabs", "kind": "tabs", "options": ["Volume", "Text"], "selected": 0, "rect": [0, 0, 200, 16]},
        {"id": "volume", "kind": "slider", "value": 12, "max": 100, "default": 65, "page": 0, "rect": [5, 20, 80, 15]},
        {"id": "outline", "kind": "check", "value": false, "default": true, "page": 1, "rect": [5, 20, 80, 12]},
        {"id": "reset", "kind": "button", "action": "defaults", "rect": [75, 75, 50, 15]},
        {"id": "2", "kind": "button", "rect": [130, 75, 50, 15]}]},
        func(value: Dictionary) -> void: responses.append(value))
    form.buttons.reset.pressed.emit()
    assert(form.values().volume == 65 and not form.values().outline)
    assert(not form.controls.outline.visible)
    assert(form.set_values({"tabs": 1, "volume": 31}))
    form.buttons.reset.pressed.emit()
    assert(form.controls.outline.visible and not form.controls.volume.visible)
    assert(form.values().outline and form.values().volume == 31)
    assert(not form.set_values({"volume": 101}))
    form.cancel()
    assert(responses.size() == 2 and responses[1].result == "2")
    panel.free()
    panel = PanelContainer.new()
    root.add_child(panel)
    form = Form.new()
    form.build(panel, {"width": 480, "height": 214, "fit_controls": true, "items": [
        {"id": "a", "kind": "check", "text": "文字速度与语音同步", "rect": [6, 31, 248, 22]},
        {"id": "b", "kind": "check", "text": "文字淡入", "rect": [6, 55, 248, 22]},
        {"id": "1", "kind": "button", "text": "OK", "rect": [381, 185, 92, 24]}]},
        func(value: Dictionary) -> void: responses.append(value))
    for dims in [Vector2(516, 254), Vector2(900, 430), Vector2(588, 292)]:
        panel.size = dims
        await process_frame
        await process_frame
        var first: Rect2 = form.controls.a.get_global_rect()
        var second: Rect2 = form.controls.b.get_global_rect()
        assert(first.has_area() and second.has_area() and first.end.y < second.position.y)
        assert(panel.get_global_rect().encloses(form.buttons["1"].get_global_rect()))
        assert(form.controls.a.scale.x == 1.0 if dims.x == 900 else form.controls.a.scale.x < 1.0)
    panel.free()
    if not await test_interactive_form() or not await test_scroll_pages():
        quit(1)
        return
    print("runtime_form_dialog_test: PASS")
    quit(0)

func tap(point: Vector2) -> void:
    for pressed in [true, false]:
        var touch := InputEventScreenTouch.new()
        touch.position = point
        touch.pressed = pressed
        Input.parse_input_event(touch)
        Input.flush_buffered_events()
        await process_frame

func swipe_up(start: Vector2) -> void:
    # ScrollContainer checks for a touchscreen before starting a touch drag.
    var was_emulating := Input.is_emulating_touch_from_mouse()
    Input.set_emulate_touch_from_mouse(true)
    var down := InputEventScreenTouch.new()
    down.position = start
    down.pressed = true
    Input.parse_input_event(down)
    for step in range(1, 6):
        var move := InputEventScreenDrag.new()
        move.relative = Vector2(0, -12)
        move.position = start + step * move.relative
        Input.parse_input_event(move)
        Input.flush_buffered_events()
    var up := InputEventScreenTouch.new()
    up.position = start - Vector2(0, 60)
    Input.parse_input_event(up)
    Input.flush_buffered_events()
    Input.set_emulate_touch_from_mouse(was_emulating)
    await process_frame

func test_interactive_form() -> bool:
    var spec := {"width": 480, "height": 250, "fit_controls": true, "items": [
        {"id": "tabs", "kind": "tabs", "options": ["显示设置", "文字设置", "音量设置", "系统设置", "其他设置", "关于", "系统信息"], "selected": 0, "rect": [0, 0, 480, 26]},
        {"id": "blocked", "kind": "button", "page": 0, "action": "event", "enabled": false, "text": "N/A", "rect": [10, 32, 96, 24]},
        {"id": "clock", "kind": "label", "page": 1, "slider_id": "speed", "unit": "s", "factor": 100, "rect": [10, 35, 88, 24]},
        {"id": "delay", "kind": "label", "page": 1, "slider_id": "speed", "offset": 2, "rect": [110, 35, 88, 24]},
        {"id": "sample", "kind": "button", "page": 1, "text": "Test", "action": "sample", "sample": "測試ABC", "speed_id": "speed", "target": "sample_text", "rect": [210, 35, 88, 24]},
        {"id": "speed", "kind": "slider", "page": 1, "value": 75, "max": 100, "rect": [10, 68, 260, 24]},
        {"id": "sample_text", "kind": "label", "page": 1, "rect": [10, 105, 200, 24]},
        {"id": "level", "kind": "slider", "page": 2, "live": true, "value": 72, "max": 100, "disabled_when": "mute", "rect": [10, 82, 330, 24]},
        {"id": "preview", "kind": "button", "action": "event", "page": 2, "disabled_when": "mute", "text": "Test", "rect": [360, 82, 100, 24]},
        {"id": "mute", "kind": "check", "page": 2, "text": "Mute", "value": true, "rect": [10, 36, 170, 24]},
        {"id": "cleanup", "kind": "button", "page": 3, "action": "event", "text": "Clear", "confirm": "Clear these entries?", "rect": [10, 76, 160, 24]},
        {"id": "faded", "kind": "button", "page": 1, "text": "Fade", "action": "sample", "sample": "ABCDEF", "iterations": 49, "divisor": 4,
            "speed_id": "speed", "target": "sample_text", "rect": [310, 35, 88, 24]},
        {"id": "1", "kind": "button", "text": "OK", "rect": [285, 218, 88, 24]},
        {"id": "2", "kind": "button", "text": "Cancel", "rect": [380, 218, 88, 24]},
    ]}
    var host_labels := ["cpu", "architecture", "memory", "os", "gpu", "cores"]
    for key in host_labels:
        spec.items.append({"id": key, "kind": "label", "page": 6, "host_info": key, "enabled": false,
            "rect": [10, 38 + 28 * host_labels.find(key), 450, 24]})
    var picture := {"id": "logo", "kind": "image", "page": 5, "image_width": 2, "image_height": 1,
        "rgba_hex": "ff7700ff0077ffaa", "rect": [20, 45, 360, 120]}
    spec.items.append(picture)
    for bad in [{"image_width": 2.5}, {"image_width": 513}, {"image_height": 0}, {"rgba_hex": 15},
                {"rgba_hex": "1234"}, {"rgba_hex": "-f7700ff0077ffaa"}, {"rgba_hex": "ff7700ff0077ffzz"}]:
        var invalid := spec.duplicate(true)
        invalid.items.back().merge(bad, true)
        assert(not Form.valid(invalid))
    assert(Form.valid(spec))
    for bad in [{"slider_id": "mute"}, {"disabled_when": "missing"}, {"host_info": "unknown"},
                {"slider_id": "speed", "factor": INF}, {"enabled": "no"}]:
        var invalid := spec.duplicate(true)
        invalid.items[2].merge(bad, true)
        assert(not Form.valid(invalid))
    var wrong_page := spec.duplicate(true)
    wrong_page.items[4].target = "cpu"
    assert(not Form.valid(wrong_page))
    root.gui_embed_subwindows = true
    root.size = Vector2i(568, 300)
    var panel := PanelContainer.new()
    root.add_child(panel)
    panel.size = Vector2(516, 254)
    var form := Form.new()
    var count := responses.size()
    form.event_requested.connect(func(data: Dictionary) -> void: events.append(data))
    form.build(panel, JSON.parse_string(JSON.stringify(spec)), func(value: Dictionary) -> void: responses.append(value))
    await process_frame
    await process_frame
    assert(form.buttons.blocked.disabled)
    await tap(form.buttons.blocked.get_global_rect().get_center())
    assert(events.is_empty())
    for index in form.tabs.tab_count:
        var rect := form.tabs.get_global_transform() * form.tabs.get_tab_rect(index)
        assert(rect.has_area() and panel.get_global_rect().encloses(rect))
        await tap(rect.get_center())
        assert(form.tabs.current_tab == index)
        for widget in form.pages:
            assert(widget.visible == (form.pages[widget] == index))
            if widget.visible:
                assert(panel.get_global_rect().encloses(widget.get_global_rect()))
    var logo: TextureRect = panel.find_child("NativeControl_logo", true, false)
    assert(logo.texture.get_size() == Vector2(2, 1) and logo.stretch_mode == TextureRect.STRETCH_KEEP_ASPECT_CENTERED)
    assert(not form.values().has("logo"))
    for key in host_labels:
        assert(not form.labels[key].text.is_empty() and form.labels[key].self_modulate.a < 1.0)
        assert(not form.values().has(key))
    assert(form.labels.architecture.text == Engine.get_architecture_name())
    assert(form.labels.os.text.begins_with(OS.get_name()))
    assert(form.labels.cores.text == str(OS.get_processor_count()))
    form.buttons.preview.pressed.emit()
    assert(events.is_empty())
    assert(form.set_values({"tabs": 1}))
    assert(form.labels.clock.text == "2.5 s" and form.labels.delay.text == "27 ms")
    assert(form.set_values({"speed": 0}))
    assert(form.labels.clock.text == "10.0 s" and form.labels.delay.text == "102 ms")
    form.buttons.sample.pressed.emit()
    assert(form.labels.sample_text.text == "測試ABC" and form.labels.sample_text.visible_characters == 0)
    form._sample_tween.custom_step(0.2)
    assert(form.labels.sample_text.visible_characters == 2)
    form.buttons.sample.pressed.emit()
    assert(form.labels.sample_text.visible_characters == 0)
    assert(form.set_values({"speed": 50}))
    form.buttons.faded.pressed.emit()
    # Two stages of truncation produce 98 ms per character.
    form._sample_tween.custom_step(0.197)
    assert(form.labels.sample_text.visible_characters == 2)
    assert(form.set_values({"speed": 100}))
    form.buttons.sample.pressed.emit()
    assert(form.labels.sample_text.visible_characters == -1 and form.labels.delay.text == "2 ms")
    assert(form.set_values({"tabs": 2}))
    assert(not form.controls.level.editable and form.buttons.preview.disabled)
    await tap(form.controls.level.get_global_rect().get_center())
    assert(form.values().level == 72 and events.is_empty())
    await tap(form.controls.mute.get_global_rect().get_center())
    assert(form.controls.level.editable and not form.buttons.preview.disabled)
    assert(form.set_values({"level": 88}))
    assert(events.is_empty())
    var bar: Rect2 = form.controls.level.get_global_rect()
    for value in [0, 50, 100]:
        await tap(Vector2(lerpf(bar.position.x + 1, bar.end.x - 1, value / 100.0), bar.get_center().y))
        assert(events.back().event == "level" and events.back().values == form.values())
        assert(absi(form.values().level - value) <= 1)
    await tap(form.buttons.preview.get_global_rect().get_center())
    assert(events.back() == {"event": "preview", "values": form.values()})
    assert(form.set_values({"tabs": 3}))
    events.clear()
    await tap(form.buttons.cleanup.get_global_rect().get_center())
    assert(form.confirmation != null and form.confirmation.visible and form.confirmation.exclusive)
    assert(root.get_visible_rect().encloses(Rect2(form.confirmation.position, form.confirmation.size)))
    assert(form.confirmation.dialog_text == "Clear these entries?")
    form.cancel()
    await process_frame
    assert(form.confirmation == null and not form.completed and events.is_empty())
    form.buttons.cleanup.pressed.emit()
    await process_frame
    await tap(Vector2(form.confirmation.position) + form.confirmation.get_cancel_button().get_global_rect().get_center())
    await process_frame
    assert(form.confirmation == null and events.is_empty())
    form.buttons.cleanup.pressed.emit()
    form.buttons["1"].pressed.emit()
    assert(not form.completed and events.is_empty())
    await process_frame
    await tap(Vector2(form.confirmation.position) + form.confirmation.get_ok_button().get_global_rect().get_center())
    assert(events == [{"event": "cleanup", "values": form.values()}])
    assert(not form.completed and responses.size() == count)
    form.cancel()
    assert(form.completed and responses.size() == count + 1 and responses.back().result == "2")
    panel.free()
    await process_frame
    return true

func test_scroll_pages() -> bool:
    var panel := PanelContainer.new()
    root.add_child(panel)
    panel.size = Vector2(484, 220)
    var form := Form.new()
    form.build(panel, {"width": 704, "height": 420, "fit_controls": true, "scroll_pages": true, "items": [
        {"id": "tabs", "kind": "tabs", "options": ["A", "B", "C", "D", "E", "F", "G"], "selected": 0, "rect": [0, 0, 704, 33]},
        {"id": "top", "kind": "check", "text": "First", "page": 0, "rect": [10, 50, 220, 26]},
        {"id": "middle", "kind": "check", "text": "Middle", "page": 0, "rect": [10, 137, 220, 26]},
        {"id": "last", "kind": "check", "text": "Last", "page": 0, "rect": [10, 337, 220, 26]},
        {"id": "volume", "kind": "slider", "max": 100, "value": 60, "page": 1, "rect": [15, 64, 180, 26]},
        {"id": "1", "kind": "button", "text": "OK", "rect": [446, 378, 119, 34]},
        {"id": "2", "kind": "button", "text": "Cancel", "rect": [575, 378, 119, 34]},
    ]}, func(value: Dictionary) -> void: responses.append(value))
    await process_frame
    await process_frame
    var scroll: ScrollContainer = panel.find_child("NativePageScroll", true, false)
    assert(scroll != null and scroll.get_v_scroll_bar().visible)
    var header := form.tabs.get_global_rect()
    var footer: Rect2 = form.buttons["1"].get_global_rect()
    assert(header.end.y <= scroll.get_global_rect().position.y and scroll.get_global_rect().end.y <= footer.position.y)
    assert(form.controls.top.get_global_rect().size.y > 26)
    await tap(form.controls.top.get_global_rect().get_center())
    assert(form.values().top)
    var clipped: Vector2 = form.controls.middle.get_global_rect().get_center()
    assert(panel.get_global_rect().has_point(clipped) and not scroll.get_global_rect().has_point(clipped))
    await tap(clipped)
    assert(not form.values().middle)
    await swipe_up(form.controls.top.get_global_rect().get_center())
    assert(scroll.scroll_vertical > 0 and form.values().top)
    var first_offset := scroll.scroll_vertical
    await swipe_up(scroll.get_global_rect().end - Vector2(34, 12))
    assert(scroll.scroll_vertical > first_offset)
    for id in ["middle", "last"]:
        scroll.ensure_control_visible(form.controls[id])
        await process_frame
        assert(scroll.get_global_rect().grow(1).encloses(form.controls[id].get_global_rect()))
        await tap(form.controls[id].get_global_rect().get_center())
        assert(form.values()[id] and scroll.scroll_vertical > 0)
        assert(header == form.tabs.get_global_rect() and footer == form.buttons["1"].get_global_rect())
    await tap(form.tabs.get_global_transform() * form.tabs.get_tab_rect(1).get_center())
    assert(form.tabs.current_tab == 1 and scroll.scroll_vertical == 0)
    assert(not form.controls.top.visible and not form.controls.volume.scrollable)
    panel.size = Vector2(848, 575)
    await process_frame
    await process_frame
    assert(not scroll.get_v_scroll_bar().visible)
    form.tabs.current_tab = 0
    assert(scroll.get_global_rect().encloses(form.controls.last.get_global_rect()))
    form.cancel()
    panel.free()
    await process_frame
    # A single page may have only a fixed action row, without a tab bar.
    panel = PanelContainer.new()
    root.add_child(panel)
    panel.size = Vector2(484, 220)
    form = Form.new()
    form.build(panel, {"width": 704, "height": 420, "fit_controls": true, "scroll_pages": true, "items": [
        {"id": "period", "kind": "slider", "page": 0, "max": 16, "value": 3, "rect": [166, 330, 325, 27]},
        {"id": "ms", "kind": "label", "page": 0, "slider_id": "period", "factor": -1, "offset": 100, "rect": [500, 330, 84, 27]},
        {"id": "2", "kind": "button", "text": "Cancel", "rect": [575, 373, 115, 33]},
    ]}, func(value: Dictionary) -> void: responses.append(value))
    await process_frame
    await process_frame
    scroll = panel.find_child("NativePageScroll", true, false)
    assert(scroll.position.y == 0 and scroll.get_v_scroll_bar().visible)
    assert(form.labels.ms.text == "3 ms")
    assert(form.set_values({"period": 16}) and form.labels.ms.text == "16 ms")
    scroll.ensure_control_visible(form.controls.period)
    await process_frame
    assert(scroll.get_global_rect().grow(1).encloses(form.controls.period.get_global_rect()))
    await tap(form.buttons["2"].get_global_rect().get_center())
    assert(form.completed and responses.back().result == "2")
    panel.free()
    await process_frame
    return true
