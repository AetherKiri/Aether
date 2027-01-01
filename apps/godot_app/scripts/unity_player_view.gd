extends Control

signal closed
signal game_ready

const UnityGame = preload("res://scripts/unity_game.gd")
const IOSSwitch = preload("res://scripts/unity_ios_switch.gd")
const SaveLocations = preload("res://scripts/game_save_locations.gd")
const EmbeddedSurface = preload("res://scripts/unity_embedded_surface.gd")
const NativeControls = preload("res://scripts/native_game_controls.gd")
var native: RefCounted
var host
var surface: EmbeddedSurface
var surface_background: ColorRect
var controls_viewport
var controls
var entry: Dictionary = {}
var game_data := ""
var switch_request := ""
var scrim: ColorRect
var center: CenterContainer
var status: Label
var progress: ProgressBar
var stop_button: Button
var timer: Timer
var playing := false
var closing := false
var _restore_backdrop := false
var player_started_at := -1
var _overlay_metrics_ready := false
var _overlay_last_bounds := Vector2.ZERO
var _overlay_last_safe := Rect2()
var _overlay_last_scale := 0.0
var _overlay_touch_positions := {}
var _virtual_mouse_synced_active := false


func setup(app) -> void:
    host = app
    set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
    timer = Timer.new()
    timer.wait_time = 0.25
    timer.timeout.connect(_poll)
    add_child(timer)
    if OS.get_name() == "Android":
        _show_android_loading()
    else:
        _setup_status_dialog()
    if OS.get_name() in ["iOS", "Android"]:
        _setup_mobile_controls()


func _show_android_loading() -> void:
    # The translucent player activity leaves this window visible during import.
    host._set_game_background(true)
    host._set_translation_loading_notice(false)
    host._show_loading_overlay(true)
    host._begin_launch_transition()
    game_ready.connect(host._hide_loading_overlay)
    closed.connect(func():
        if not playing:
            host._hide_loading_overlay()
        host._set_game_background(false))


func _setup_status_dialog() -> void:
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


func _setup_mobile_controls() -> void:
    controls_viewport = NativeControls.new()
    controls_viewport.use_external_compositor = true
    add_child(controls_viewport)
    controls_viewport.setup(host)
    controls = controls_viewport.controls
    controls_viewport.frame_ready.connect(_present_controls)
    controls.key_event_requested.connect(_on_virtual_key)
    controls.pointer_move_requested.connect(_on_virtual_pointer_move)
    controls.pointer_button_requested.connect(_on_virtual_pointer_button)
    controls.pointer_scroll_requested.connect(_on_virtual_pointer_scroll)
    controls.menu_open_changed.connect(func(_open): _sync_virtual_mouse())
    controls.virtual_controls_requested.connect(_sync_virtual_mouse)
    controls.input_mode_changed.connect(func(_mode): _sync_virtual_mouse())
    controls.keyboard_requested.connect(func():
        _sync_virtual_mouse()
        if native != null and native.has_method("show_keyboard"):
            native.show_keyboard()
        elif DisplayServer.has_feature(DisplayServer.FEATURE_VIRTUAL_KEYBOARD):
            DisplayServer.virtual_keyboard_show(""))


func open_entry(game_entry: Dictionary, route: Dictionary) -> String:
    entry = game_entry.duplicate(true)
    if controls != null:
        controls.set_layout_profiles(host._virtual_button_layouts(String(entry.get("path", ""))))
    var root := String(route.root)
    var relative := String(route.entry)
    if relative.is_empty():
        return host._t("unity.data_missing")
    var data := ProjectSettings.globalize_path(root.path_join(relative).simplify_path())
    var backend := UnityGame.backend(data)
    if backend.is_empty():
        return host._t("unity.data_missing")
    var revision := UnityGame.version(data)
    if (backend == "IL2CPP" and not UnityGame.supports_x86_il2cpp(revision)
            and UnityGame.has_x86_game_assembly(data)):
        return host._t("unity.il2cpp_x86")
    if OS.get_name() == "Linux":
        native = preload("res://scripts/unity_linux_player.gd").new()
    elif OS.get_name() == "Android" and Engine.has_singleton("AndroidRuntime"):
        native = preload("res://scripts/unity_android_player.gd").new()
    elif ClassDB.class_exists("AetherUnityPlayer"):
        native = ClassDB.instantiate("AetherUnityPlayer")
    else:
        return host._t("unity.unavailable")
    var player_version := revision
    if backend == "IL2CPP":
        if not native.has_method("get_il2cpp_versions") or not native.get_il2cpp_versions().has(revision):
            return host._t("unity.il2cpp_pack", [revision])
    else:
        var versions: PackedStringArray = native.get_versions()
        if versions.is_empty():
            return host._t("unity.unavailable")
        player_version = UnityGame.mono_player_version(revision, versions)
        if player_version.is_empty():
            return host._t("unity.version", [revision if not revision.is_empty() else "?", ", ".join(versions)])
        if not native.can_load_mono(player_version):
            return host._t("unity.interpreter", [player_version])
    var cache: Dictionary = host._prepare_game_cache(entry, "unity")
    if cache.error != OK:
        return error_string(cache.error)
    var save_bank := SaveLocations.prepare_unity(root)
    if not String(save_bank.error).is_empty():
        return String(save_bank.error)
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
        if backend == "IL2CPP":
            game_ready.connect(surface.watch_startup, CONNECT_ONE_SHOT)
            surface.startup_wait_changed.connect(_show_startup_wait)
        surface.failed.connect(_failed)
        surface.exit_requested.connect(close)
    game_data = data
    native.open(data, player_version, import_cache, String(save_bank.path))
    if native.get_state() == "error":
        return native.get_error()
    if status != null:
        status.text = host._t("unity.preparing")
    timer.start()
    return ""


func _show_startup_wait(waiting: bool) -> void:
    progress.indeterminate = waiting
    progress.visible = waiting
    status.text = host._t("unity.preparing" if waiting else "unity.running")
    if surface != null:
        scrim.visible = waiting
        center.visible = waiting


func _poll() -> void:
    if closing or native == null:
        return
    match String(native.get_state()):
        "running":
            var now := Time.get_ticks_msec()
            if player_started_at < 0:
                player_started_at = now
            if surface != null and ((not surface.authenticated and now - player_started_at > 120000)
                    or (surface.disconnected_at > 0 and now - surface.disconnected_at > 2000)):
                _failed(host._t("unity.window_unavailable"))
                return
            if not playing and (surface == null or surface.image_texture != null):
                playing = true
                if status != null:
                    _show_startup_wait(false)
                    stop_button.text = host._t("dialog.exit_game_confirm")
                # A native Unity window on iOS and the embedded surface on
                # macOS cover the shell. Its animated backdrop is a sibling
                # of shell_root, and otherwise keeps Metal drawing offscreen.
                var exclusive_overlay := controls_viewport != null and OS.get_name() != "Android"
                if surface != null or exclusive_overlay:
                    host.shell_root.hide()
                    _restore_backdrop = host.bg_rect.visible
                    host.bg_rect.hide()
                if surface != null:
                    surface_background.show()
                    surface.show()
                    surface.grab_focus()
                if controls_viewport != null:
                    _sync_overlay_metrics()
                    if exclusive_overlay:
                        controls_viewport.set_exclusive_presentation(true)
                game_ready.emit()
            elif playing and controls_viewport != null:
                _sync_overlay_metrics()
        "restart_required":
            timer.stop()
            host._game_save_sync().stop()
            host._set_game_runtime_orientation(false)
            switch_request = IOSSwitch.request_path()
            var error := IOSSwitch.queue(switch_request, host.launcher_data_dir, entry, game_data)
            if error != OK:
                _failed(error_string(error))
                return
            progress.indeterminate = false
            progress.hide()
            var title: String = host._game_display_title(entry)
            status.text = host._t("unity.switch_game", [title.left(45) + "…" if title.length() > 46 else title])
            # The existing Cancel button disarms the request. Returning from
            # the background without terminating Aether must not launch it.
            timer.timeout.disconnect(_poll)
            timer.one_shot = true
            timer.timeout.connect(close)
            timer.start(IOSSwitch.MAX_AGE_SECONDS)
        "closed":
            close()
        "error":
            _failed(String(native.get_error()))


func _process(_delta: float) -> void:
    if closing or not playing or native == null or controls_viewport == null:
        return
    var events: Array = native.poll_overlay_events()
    if events.is_empty():
        return
    # Refresh window geometry on the status timer and before mapping a
    # touch. Keep input responsive without a synchronous UIKit call per tick.
    _sync_overlay_metrics()
    var view_size: Vector2 = controls_viewport.view_size
    for item in events:
        if not (item is Dictionary):
            continue
        var idx := int(item.get("index", 0))
        var phase := int(item.get("phase", 0))
        if idx < 0 or phase == 3:
            if _overlay_touch_positions.has(0):
                _push_gui_button(false, Vector2(-1000, -1000))
            _overlay_touch_positions.clear()
            controls.cancel_input()
            _virtual_mouse_synced_active = false
            controls_viewport.invalidate()
            continue
        var point := Vector2(float(item.get("x", 0.0)), float(item.get("y", 0.0))) * view_size
        # Touch drives gestures and key caps. Only the primary mouse stream
        # goes to the GUI, or a single tap activates the same Button twice.
        if phase == 1:
            if not _overlay_touch_positions.has(idx):
                continue
            var drag := InputEventScreenDrag.new()
            drag.index = idx
            drag.position = point
            drag.relative = point - Vector2(_overlay_touch_positions[idx])
            _overlay_touch_positions[idx] = point
            controls.routes_pointer(drag)
            if idx == 0 and not controls.cap_input_handled:
                var motion := InputEventMouseMotion.new()
                motion.device = -1
                motion.position = point
                motion.global_position = point
                motion.relative = drag.relative
                motion.button_mask = MOUSE_BUTTON_MASK_LEFT
                controls_viewport.push_gui_input(motion)
        else:
            if phase == 0:
                _overlay_touch_positions[idx] = point
            elif not _overlay_touch_positions.erase(idx):
                continue
            var touch := InputEventScreenTouch.new()
            touch.index = idx
            touch.pressed = phase == 0
            touch.position = point
            controls.routes_pointer(touch)
            if idx == 0 and not controls.cap_input_handled:
                _push_gui_button(touch.pressed, point)
        controls_viewport.invalidate()
    _sync_virtual_mouse()


func _push_gui_button(pressed: bool, point: Vector2) -> void:
    var button := InputEventMouseButton.new()
    button.device = -1
    button.button_index = MOUSE_BUTTON_LEFT
    button.pressed = pressed
    button.position = point
    button.global_position = point
    controls_viewport.push_gui_input(button)


func _sync_overlay_metrics() -> void:
    if native == null or controls_viewport == null:
        return
    var metrics: Dictionary = native.get_overlay_metrics()
    if metrics.is_empty():
        return
    var bounds := Vector2(float(metrics.get("width", 0.0)), float(metrics.get("height", 0.0)))
    if bounds.x < 1.0 or bounds.y < 1.0:
        return
    var safe := Rect2(
        float(metrics.get("safe_x", 0.0)),
        float(metrics.get("safe_y", 0.0)),
        float(metrics.get("safe_w", bounds.x)),
        float(metrics.get("safe_h", bounds.y))
    )
    if not safe.has_area():
        safe = Rect2(Vector2.ZERO, bounds)
    # The host reports logical points. Capping its backing scale would make
    # the compositor stretch the entire overlay on high-density displays.
    var scale := float(metrics.get("scale", 2.0))
    if not is_finite(scale) or scale <= 0.0:
        return
    if (
        not _overlay_metrics_ready
        or not bounds.is_equal_approx(_overlay_last_bounds)
        or not safe.is_equal_approx(_overlay_last_safe)
        or not is_equal_approx(scale, _overlay_last_scale)
    ):
        _overlay_last_bounds = bounds
        _overlay_last_safe = safe
        _overlay_last_scale = scale
        controls_viewport.layout(Rect2(Vector2.ZERO, bounds), bounds, safe, scale)
        if not _overlay_metrics_ready:
            _overlay_metrics_ready = true
            controls_viewport.set_enabled(true)
            _sync_virtual_mouse()


func _present_controls(frame: Dictionary) -> void:
    if closing or not playing or native == null or controls_viewport == null:
        return
    var img: Image = controls_viewport.last_image
    if img == null or img.is_empty():
        return
    native.present_controls(img, frame.get("regions", []))


func _sync_virtual_mouse() -> void:
    if closing or not playing or native == null or controls == null:
        return
    var active: bool = controls.is_panel_open() and not controls.is_touch_mode()
    if active == _virtual_mouse_synced_active:
        return
    _virtual_mouse_synced_active = active
    if active:
        var pos: Vector2 = controls.cursor_screen_position() / controls_viewport.view_size.max(Vector2.ONE)
        native.send_pointer_event(0, pos.x, pos.y, 0.0, 0.0, 0, true)
    else:
        native.send_pointer_event(3, 0.0, 0.0, 0.0, 0.0, 0, false)


func _on_virtual_key(pressed: bool, key_code: int, modifiers: int) -> void:
    if closing or not playing or native == null:
        return
    native.send_key_event(pressed, key_code, modifiers)


func _on_virtual_pointer_move(screen_position: Vector2, screen_delta: Vector2) -> void:
    if closing or not playing or native == null or controls_viewport == null:
        return
    var vs: Vector2 = controls_viewport.view_size.max(Vector2.ONE)
    _virtual_mouse_synced_active = true
    native.send_pointer_event(0, screen_position.x / vs.x, screen_position.y / vs.y, screen_delta.x / vs.x, screen_delta.y / vs.y, 0, true)


func _on_virtual_pointer_button(pressed: bool, button: int, _modifiers: int, screen_position: Vector2) -> void:
    if closing or not playing or native == null or controls_viewport == null:
        return
    var vs: Vector2 = controls_viewport.view_size.max(Vector2.ONE)
    var use_pos: bool = controls != null and not controls.is_touch_mode()
    var nx := screen_position.x / vs.x if use_pos else -1.0
    var ny := screen_position.y / vs.y if use_pos else -1.0
    if use_pos:
        _virtual_mouse_synced_active = true
    native.send_pointer_event(1, nx, ny, 0.0, 0.0, button, pressed)


func _on_virtual_pointer_scroll(delta_y: float, screen_position: Vector2) -> void:
    if closing or not playing or native == null or controls_viewport == null:
        return
    var vs: Vector2 = controls_viewport.view_size.max(Vector2.ONE)
    native.send_pointer_event(2, screen_position.x / vs.x, screen_position.y / vs.y, 0.0, delta_y, 0, false)


func _failed(message: String) -> void:
    close()
    host._show_message(message)


func close(app_terminating := false) -> void:
    if closing:
        return
    closing = true
    timer.stop()
    if not app_terminating:
        IOSSwitch.cancel(switch_request)
    _overlay_touch_positions.clear()
    _virtual_mouse_synced_active = false
    if controls_viewport != null:
        controls_viewport.set_exclusive_presentation(false)
        controls_viewport.set_enabled(false)
    if surface != null:
        surface.close()
    if native != null:
        if OS.get_name() == "iOS" and native.has_method("set_controls_visible"):
            native.set_controls_visible(false)
        native.close()
        native = null
    if _restore_backdrop:
        host.bg_rect.show()
    closed.emit()
    queue_free()
