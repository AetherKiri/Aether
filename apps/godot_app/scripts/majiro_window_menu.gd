extends MenuBar

signal command_selected(id: String)

var entries: Array = []

func install(source: Array) -> void:
    if entries == source:
        return
    entries = source.duplicate(true)
    for child in get_children():
        remove_child(child)
        child.queue_free()
    prefer_global_menu = true
    for entry: Dictionary in entries:
        var menu := PopupMenu.new()
        add_child(menu)
        set_menu_title(get_menu_count() - 1, _title(String(entry.get("label", ""))))
        if entry.has("children"):
            _populate(menu, entry.children)
        else:
            # A Windows menu bar can have direct commands at its top level.
            var command := String(entry.get("id", ""))
            if not command.is_empty():
                menu.about_to_popup.connect(func() -> void:
                    command_selected.emit(command)
                    menu.hide.call_deferred()
                )

func _title(text: String) -> String:
    var fields := text.split("\t", true, 1)
    var title := fields[0]
    var accelerator := title.find("(&")
    if accelerator >= 0 and title.substr(accelerator + 3, 1) == ")":
        title = title.erase(accelerator, 4)
    return title.replace("&&", "&")

func _populate(menu: PopupMenu, source: Array) -> void:
    for entry: Dictionary in source:
        var raw := String(entry.get("label", ""))
        if raw.is_empty():
            menu.add_separator()
        elif entry.has("children"):
            var child := PopupMenu.new()
            menu.add_submenu_node_item(_title(raw), child)
            _populate(child, entry.children)
        else:
            var index := menu.item_count
            var id := int(entry.id)
            menu.add_item(_title(raw), id)
            menu.set_item_disabled(index, not bool(entry.get("enabled", true)))
            if entry.has("checked"):
                menu.set_item_as_checkable(index, true)
                menu.set_item_checked(index, bool(entry.checked))
            var fields := raw.split("\t", false, 1)
            if fields.size() == 2:
                menu.set_item_accelerator(index, OS.find_keycode_from_string(fields[1]))
    menu.id_pressed.connect(func(id: int) -> void: command_selected.emit(str(id)))
