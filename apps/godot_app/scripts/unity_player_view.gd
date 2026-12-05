extends Control

signal closed
signal game_ready

const UnityGame = preload("res://scripts/unity_game.gd")
const SaveLocations = preload("res://scripts/game_save_locations.gd")
const EmbeddedSurface = preload("res://scripts/unity_embedded_surface.gd")
var native: RefCounted
var host
var surface: EmbeddedSurface
var surface_background: ColorRect
var scrim: ColorRect
var center: CenterContainer
var status: Label
var progress: ProgressBar
var stop_button: Button
var timer: Timer
var playing := false
var closing := false
var player_started_at := -1


func setup(app) -> void:
    host = app
    set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    scrim = host._modal_scrim(0.32)
    add_child(scrim)
    center = CenterContainer.new()
    add_child(center)
    center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    var panel := PanelContainer.new()
    panel.add_theme_stylebox_override("panel", host._dialog_style())
    center.add_child(panel)
    var fit_panel := func():
        panel.custom_minimum_size.x = clampf(size.x - 32.0, 0.0, 420.0)
    resized.connect(fit_panel)
    fit_panel.call()
    var actions := VBoxContainer.new()
    actions.add_theme_constant_override("separation", 16)
    panel.add_child(actions)
    status = Label.new()
    status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
    status.add_theme_font_size_override("font_size", 18)
    status.add_theme_color_override("font_color", host.ui_tokens.text_primary)
    actions.add_child(status)
    progress = ProgressBar.new()
    progress.indeterminate = true
    progress.show_percentage = false
    progress.custom_minimum_size.y = 6
    actions.add_child(progress)
    var buttons: HBoxContainer = host._dialog_button_row()
    actions.add_child(buttons)
    stop_button = host._secondary_dialog_button(host._t("dialog.cancel"))
    stop_button.pressed.connect(close)
    buttons.add_child(stop_button)
    stop_button.grab_focus()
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
    var import_cache := String(cache.path).path_join("unity")
    if OS.get_name() == "macOS":
        surface_background = ColorRect.new()
        surface_background.color = Color.BLACK
        add_child(surface_background)
        move_child(surface_background, 0)
        surface_background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        surface_background.hide()
        surface = EmbeddedSurface.new()
        add_child(surface)
        move_child(surface, 1)
        surface.hide()
        var error := surface.start(ProjectSettings.globalize_path(import_cache))
        if error != OK:
            return error_string(error)
        surface.first_frame.connect(_poll)
        surface.failed.connect(_failed)
        surface.exit_requested.connect(close)
    native.open(data, revision, import_cache, String(banks.main.path))
    if native.get_state() == "error":
        return native.get_error()
    status.text = host._t("unity.preparing")
    timer.start()
    return ""


func _poll() -> void:
    if closing or native == null:
        return
    match String(native.get_state()):
        "running":
            var now := Time.get_ticks_msec()
            if player_started_at < 0:
                player_started_at = now
            if surface != null and ((not surface.authenticated and now - player_started_at > 30000)
                    or (surface.disconnected_at > 0 and now - surface.disconnected_at > 2000)):
                _failed(host._t("unity.window_unavailable"))
                return
            if not playing and (surface == null or surface.image_texture != null):
                playing = true
                progress.indeterminate = false
                progress.hide()
                status.text = host._t("unity.running")
                stop_button.text = host._t("dialog.exit_game_confirm")
                if surface != null:
                    scrim.hide()
                    center.hide()
                    host.shell_root.hide()
                    surface_background.show()
                    surface.show()
                    surface.grab_focus()
                game_ready.emit()
        "closed":
            close()
        "error":
            _failed(String(native.get_error()))


func _failed(message: String) -> void:
    close()
    host._show_message(message)


func close() -> void:
    if closing:
        return
    closing = true
    timer.stop()
    if surface != null:
        surface.close()
    if native != null:
        native.close()
        native = null
    closed.emit()
    queue_free()
