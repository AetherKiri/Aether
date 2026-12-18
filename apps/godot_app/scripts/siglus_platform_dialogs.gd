extends RefCounted

# The browser owns authentication and the final publish action. No OAuth
# credentials or automatic posting are performed by the game runtime.
static func tweet(parent: Node, fields: Dictionary, done: Callable, preview: Image) -> ConfirmationDialog:
    var dialog := ConfirmationDialog.new()
    dialog.title = "Share on X"
    dialog.ok_button_text = "Open browser composer"
    dialog.exclusive = true
    var box := VBoxContainer.new()
    box.add_theme_constant_override("separation", 12)
    dialog.add_child(box)
    var text := TextEdit.new()
    text.text = String(fields.get("text", ""))
    text.custom_minimum_size = Vector2(580, 140)
    box.add_child(text)
    var notice := Label.new()
    notice.text = "Nothing is posted automatically. Attach a saved screenshot in the browser if wanted."
    notice.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    box.add_child(notice)
    if preview != null and not preview.is_empty():
        var image := TextureRect.new()
        image.texture = ImageTexture.create_from_image(preview)
        image.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
        image.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
        image.custom_minimum_size = Vector2(580, 240)
        box.add_child(image)
        dialog.add_button("Save screenshot…", false, "capture")
        dialog.custom_action.connect(func(action: StringName):
            if action == &"capture":
                _save_preview(dialog, preview)
        )
    dialog.confirmed.connect(func():
        var error := OS.shell_open("https://x.com/intent/tweet?text=" + text.text.uri_encode())
        if error != OK:
            push_error("Unable to open X composer: %s" % error_string(error))
        done.call()
        dialog.queue_free()
    )
    var cancel := func() -> void:
        if not dialog.is_queued_for_deletion():
            done.call()
            dialog.queue_free()
    dialog.canceled.connect(cancel)
    dialog.close_requested.connect(cancel)
    parent.add_child(dialog)
    dialog.popup_centered()
    text.grab_focus()
    return dialog

static func _save_preview(parent: Node, preview: Image) -> void:
    var picker := FileDialog.new()
    picker.title = "Save screenshot"
    picker.file_mode = FileDialog.FILE_MODE_SAVE_FILE
    picker.access = FileDialog.ACCESS_FILESYSTEM
    picker.use_native_dialog = true
    picker.add_filter("*.png ; PNG image")
    picker.current_file = "capture.png"
    picker.file_selected.connect(func(path: String):
        var error := preview.save_png(path)
        if error != OK:
            push_error("Unable to save screenshot: %s" % error_string(error))
        picker.queue_free()
    )
    picker.canceled.connect(picker.queue_free)
    parent.add_child(picker)
    picker.popup_centered(Vector2i(800, 600))

static func joypad(parent: Node, mapping: RefCounted, done: Callable, language: String = "en") -> ConfirmationDialog:
    var chinese := language.begins_with("zh")
    var dialog := ConfirmationDialog.new()
    dialog.title = "手柄按键设置" if chinese else "Siglus gamepad bindings"
    dialog.ok_button_text = "保存" if chinese else "Save"
    dialog.cancel_button_text = "取消" if chinese else "Cancel"
    dialog.exclusive = true
    var box := VBoxContainer.new()
    dialog.add_child(box)
    var devices := Label.new()
    var names := PackedStringArray()
    for device in Input.get_connected_joypads():
        names.append(Input.get_joy_name(device))
    devices.text = "Connected: " + ", ".join(names) if not names.is_empty() else "No gamepad connected. Bindings can still be edited."
    if chinese:
        devices.text = "已连接手柄 " + ", ".join(names) if not names.is_empty() else "未连接手柄，仍可编辑按键设置。"
    devices.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    box.add_child(devices)
    var scroll := ScrollContainer.new()
    scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
    var available := parent.get_viewport().get_visible_rect().size
    scroll.custom_minimum_size = Vector2(clampf(available.x - 64, 240, 520), clampf(available.y - 180, 100, 400))
    box.add_child(scroll)
    var rows := VBoxContainer.new()
    rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
    scroll.add_child(rows)
    var choices := {0: "Raw only", 13: "Decide / Enter", 27: "Cancel / Escape", 32: "Space", 17: "Skip / Control", 9: "Tab", 33: "Page Up", 34: "Page Down", 37: "Left", 38: "Up", 39: "Right", 40: "Down"}
    if chinese:
        choices = {0: "仅手柄", 13: "确定 / Enter", 27: "取消 / Esc", 32: "空格", 17: "快进 / Ctrl", 9: "Tab", 33: "上一页", 34: "下一页", 37: "左", 38: "上", 39: "右", 40: "下"}
    var edited: Dictionary = mapping.bindings.duplicate()
    for button in range(32):
        var row := HBoxContainer.new()
        rows.add_child(row)
        var label := Label.new()
        label.text = ("按键 %d" if chinese else "Button %d") % (button + 1)
        label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
        row.add_child(label)
        var select := OptionButton.new()
        for vk in choices:
            select.add_item(choices[vk], vk)
        var current := int(edited.get(button, 0))
        if not choices.has(current):
            select.add_item("VK 0x%02X" % current, current)
        select.select(select.get_item_index(current))
        select.item_selected.connect(func(index: int): edited[button] = select.get_item_id(index))
        row.add_child(select)
    dialog.confirmed.connect(func():
        mapping.bindings = edited
        var error: int = mapping.save_config()
        if error != OK:
            push_error("Unable to save gamepad bindings: %s" % error_string(error))
        done.call()
        dialog.queue_free()
    )
    var cancel := func() -> void:
        if not dialog.is_queued_for_deletion():
            done.call()
            dialog.queue_free()
    dialog.canceled.connect(cancel)
    dialog.close_requested.connect(cancel)
    parent.add_child(dialog)
    dialog.popup_centered()
    return dialog

# The script is already inside its CONFIG_SCENE when it asks for a single
# settings page. Closing this host dialog returns directly to that scene.
static func settings(parent: Node, operation: String, fields: Dictionary, done: Callable, language: String) -> ConfirmationDialog:
    var chinese := language.begins_with("zh")
    var dialog := ConfirmationDialog.new()
    dialog.ok_button_text = "确定" if chinese else "OK"
    dialog.cancel_button_text = "取消" if chinese else "Cancel"
    dialog.exclusive = true
    var box := VBoxContainer.new()
    box.add_theme_constant_override("separation", 12)
    box.custom_minimum_size.x = clampf(parent.get_viewport().get_visible_rect().size.x - 64, 220, 380)
    dialog.add_child(box)
    var collect: Callable
    if operation == "siglus_font_config":
        dialog.title = "文字设置" if chinese else "Text settings"
        var font := OptionButton.new()
        var current := String(fields.get("font", ""))
        var names := String(fields.get("fonts", "")).split("\n", false)
        if not current.is_empty() and not names.has(current):
            names.insert(0, current)
        for family in names:
            font.add_item(family)
        font.select(maxi(0, names.find(current)))
        font.fit_to_longest_item = false
        box.add_child(font)
        var bold := CheckBox.new()
        bold.text = "粗体" if chinese else "Bold"
        bold.button_pressed = fields.get("bold") == "1"
        box.add_child(bold)
        var decoration := OptionButton.new()
        var options := ["无修饰", "阴影", "描边", "描边和阴影"] if chinese else ["Plain", "Shadow", "Outline", "Outline and shadow"]
        for option in options:
            decoration.add_item(option)
        decoration.select(clampi(int(fields.get("decoration", 2)), 0, 3))
        box.add_child(decoration)
        collect = func() -> Dictionary:
            return {"font": font.text, "bold": int(bold.button_pressed), "decoration": decoration.selected}
    else:
        # Aether chooses a decoder for the movie format. Windows MCI and
        # Windows Media Player are unavailable on the embedded host.
        dialog.title = "影片设置" if chinese else "Movie settings"
        var info := Label.new()
        info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
        info.text = "Aether 根据影片格式自动选择播放器。" if chinese else "Aether selects the player automatically for each movie format."
        box.add_child(info)
        var enabled := CheckBox.new()
        enabled.text = "播放影片声音" if chinese else "Movie audio"
        enabled.button_pressed = fields.get("enabled") == "1"
        box.add_child(enabled)
        var volume := HSlider.new()
        volume.max_value = 255
        volume.step = 1
        volume.value = int(fields.get("volume", 255))
        volume.editable = enabled.button_pressed
        enabled.toggled.connect(func(on: bool): volume.editable = on)
        box.add_child(volume)
        collect = func() -> Dictionary:
            return {"enabled": int(enabled.button_pressed), "volume": int(volume.value)}
    dialog.confirmed.connect(func():
        done.call(collect.call())
        dialog.queue_free()
    )
    var cancel := func() -> void:
        if not dialog.is_queued_for_deletion():
            done.call()
            dialog.queue_free()
    dialog.canceled.connect(cancel)
    dialog.close_requested.connect(cancel)
    parent.add_child(dialog)
    dialog.popup_centered()
    return dialog
