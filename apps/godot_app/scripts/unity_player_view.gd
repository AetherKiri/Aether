extends ColorRect

signal closed
signal game_ready

const UnityGame = preload("res://scripts/unity_game.gd")
const SaveLocations = preload("res://scripts/game_save_locations.gd")
var native: RefCounted
var host
var status: Label
var timer: Timer
var playing := false
var closing := false


func setup(app) -> void:
    host = app
    set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    color = Color("#16181d")
    var center := CenterContainer.new()
    add_child(center)
    center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    var actions := VBoxContainer.new()
    center.add_child(actions)
    status = Label.new()
    status.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
    actions.add_child(status)
    var back := Button.new()
    back.text = host._t("dialog.cancel")
    back.pressed.connect(close)
    actions.add_child(back)
    timer = Timer.new()
    timer.wait_time = 0.25
    timer.timeout.connect(_poll)
    add_child(timer)


func open_entry(entry: Dictionary, route: Dictionary) -> String:
    var root := String(route.root)
    var relative := String(route.entry)
    if relative.is_empty():
        return host._t("unity.data_missing")
    var data := ProjectSettings.globalize_path(root.path_join(relative).simplify_path())
    var backend := UnityGame.backend(data)
    if backend.is_empty():
        return host._t("unity.data_missing")
    var revision := UnityGame.version(data)
    if OS.get_name() == "Linux":
        native = preload("res://scripts/unity_linux_player.gd").new()
    elif OS.get_name() == "Android" and Engine.has_singleton("AndroidRuntime"):
        native = preload("res://scripts/unity_android_player.gd").new()
    elif ClassDB.class_exists("AetherUnityPlayer"):
        native = ClassDB.instantiate("AetherUnityPlayer")
    else:
        return host._t("unity.unavailable")
    var versions: PackedStringArray
    if backend == "IL2CPP":
        if native.has_method("get_il2cpp_versions"):
            versions = native.get_il2cpp_versions()
        if versions.is_empty():
            return host._t("unity.il2cpp_pack", [revision])
    else:
        versions = native.get_versions()
    if versions.is_empty():
        return host._t("unity.unavailable")
    if not versions.has(revision):
        return host._t("unity.version", [revision if not revision.is_empty() else "?", ", ".join(versions)])
    if backend == "Mono" and not native.can_load_mono(revision):
        return host._t("unity.interpreter", [revision])
    var cache: Dictionary = host._prepare_game_cache(entry, "unity")
    if cache.error != OK:
        return error_string(cache.error)
    var banks: Dictionary = SaveLocations.resolve(root, "unity", entry)
    native.open(data, revision, String(cache.path).path_join("unity"), String(banks.main.path))
    if native.get_state() == "error":
        return native.get_error()
    status.text = host._t("unity.preparing")
    timer.start()
    return ""


func _poll() -> void:
    match String(native.get_state()):
        "running":
            if not playing:
                playing = true
                status.text = host._t("unity.running")
                game_ready.emit()
        "closed":
            close()
        "error":
            var error := String(native.get_error())
            close()
            host._show_message(error)


func close() -> void:
    if closing:
        return
    closing = true
    timer.stop()
    if native != null:
        native.close()
        native = null
    closed.emit()
    queue_free()
