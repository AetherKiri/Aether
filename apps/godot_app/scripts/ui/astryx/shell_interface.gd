extends Node
## Optional shell presenter. Runtime, library, import and settings remain owned by main.gd.
## This node survives the classic shell's style rebuilds; no classic view is reparented.
const VIEW := preload("res://scripts/ui/astryx/astryx_shell.gd")
const PREFERENCES := "user://astryx_shell.cfg"
const APP_ICON := preload("res://scripts/ui/app_icon.gd")
const THEMES := ["light", "dark", "system"]
var host
var enabled := true
var theme_mode := "light"
var draft_theme := "light"
var background_effects := true
var draft_background_effects := true
var library_display := "cards"
var view: Control
var backdrop: ColorRect
var safe_cover_clip: ColorRect
var elapsed := 0.0
var state_signature := ""
var library_revision := 0
var observed_modal_layer: Control
var modal_style_pending := false

func _ready() -> void:
    host = get_parent()
    load_preferences()
    set_process(false)
    host.ready.connect(_attach, CONNECT_ONE_SHOT)

func load_preferences(path: String = PREFERENCES) -> void:
    var config := ConfigFile.new()
    enabled = true
    if config.load(path) == OK:
        enabled = String(config.get_value("shell", "interface", "astryx")) == "astryx"
        theme_mode = String(config.get_value("shell", "theme", "light"))
        background_effects = bool(config.get_value("shell", "background_effects", true))
        library_display = String(config.get_value("shell", "library_display", "cards"))
    if theme_mode not in THEMES:
        theme_mode = "light"
    draft_theme = theme_mode
    draft_background_effects = background_effects
    if library_display not in ["cards", "list"]:
        library_display = "cards"

func save_preferences(path: String = PREFERENCES) -> Error:
    var config := ConfigFile.new()
    config.set_value("shell", "interface", "astryx" if enabled else "classic")
    config.set_value("shell", "theme", theme_mode)
    config.set_value("shell", "background_effects", background_effects)
    config.set_value("shell", "library_display", library_display)
    return config.save(path)

func set_library_display(value: String) -> void:
    if value not in ["cards", "list"] or value == library_display:
        return
    var previous := library_display
    library_display = value
    if save_preferences() != OK:
        library_display = previous
        view.show_notice(text("展示方式保存失败，请重试。", "Could not save display preference. Try again.", "表示設定を保存できませんでした。", "顯示方式儲存失敗，請重試。", "No se ha podido guardar la preferencia de vista. Vuelve a intentarlo."))
        return
    view.rebuild()

func _attach() -> void:
    _apply_app_icon()
    set_process(true)
    if enabled:
        _ensure_view()
    host._configure_mobile_window()

func effective_theme() -> String:
    if draft_theme == "system":
        return "dark" if host.system_dark else "light"
    return draft_theme

func sync_system_theme() -> void:
    if draft_theme != "system" or not is_instance_valid(view) or view.design.mode == effective_theme():
        return
    view.rebuild(true)
    if theme_mode == "system" and _icon_platform() not in ["iOS", "Android"]:
        _apply_app_icon()

func system_bar_color() -> Color:
    return Color(String(VIEW.DESIGN.TOKENS.VALUES[effective_theme()]["surface"]))

func _ensure_view() -> void:
    if not is_instance_valid(host.shell_root):
        return
    if not is_instance_valid(backdrop):
        backdrop = ColorRect.new()
        backdrop.name = "AstryxBackdrop"
        backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
        backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
        host.add_child(backdrop)
    if backdrop.get_index() != host.shell_root.get_index() - 1:
        host.move_child(backdrop, host.shell_root.get_index() - (1 if backdrop.get_index() < host.shell_root.get_index() else 0))
    if not is_instance_valid(view):
        view = VIEW.new()
        view.name = "AstryxShell"
        view.setup(self)
        host.shell_root.add_child(view)
        state_signature = _state_signature()
    if observed_modal_layer != host.modal_layer:
        if is_instance_valid(observed_modal_layer):
            observed_modal_layer.child_entered_tree.disconnect(_modal_child_entered)
        observed_modal_layer = host.modal_layer
        observed_modal_layer.child_entered_tree.connect(_modal_child_entered)
        _modal_child_entered(observed_modal_layer)
    view.visible = enabled
    _hide_classic_chrome()

func _hide_classic_chrome() -> void:
    for control in [host.shell_content, host.shell_sidebar, host.shell_compact_header, host.shell_compact_topbar, host.shell_safe_top_fill]:
        if is_instance_valid(control):
            control.hide()

func _process(delta: float) -> void:
    if not enabled:
        return
    _ensure_view()
    if not is_instance_valid(view):
        return
    backdrop.visible = host.shell_root.visible
    # The classic shader requests redraws for TIME even behind this opaque layer.
    host.bg_rect.visible = not backdrop.visible
    var color: Color = view.design.color("surface" if view.phone else "canvas")
    if backdrop.color != color:
        backdrop.color = color
    _sync_safe_top_cover()
    elapsed += delta
    if elapsed < 0.15:
        return
    elapsed = 0.0
    sync_state()
    view.sync_dirty_state()

func _sync_safe_top_cover() -> void:
    var source: TextureRect = view.detail_backdrop
    if not is_instance_valid(source) and is_instance_valid(view.outgoing_page):
        source = view.outgoing_page.find_child("AstryxDetailBackdrop", true, false)
    if not is_instance_valid(source) or not source.is_visible_in_tree() or source.texture == null:
        if is_instance_valid(safe_cover_clip):
            safe_cover_clip.hide()
        return
    var top := maxf(0.0, view.global_position.y)
    # One image extends through the safe edge. Splitting it into two clipped
    # images leaves a seam at fractional scales; only its opaque base extends.
    source.offset_top = -top
    if top <= 0.0:
        if is_instance_valid(safe_cover_clip):
            safe_cover_clip.hide()
        return
    if not is_instance_valid(safe_cover_clip):
        safe_cover_clip = ColorRect.new()
        safe_cover_clip.name = "AstryxSafeTopSurface"
        safe_cover_clip.mouse_filter = Control.MOUSE_FILTER_IGNORE
        backdrop.add_child(safe_cover_clip)
    safe_cover_clip.show()
    safe_cover_clip.color = view.design.color("surface")
    safe_cover_clip.global_position = Vector2(source.global_position.x, 0.0)
    # Opaque overlap is behind the page; the translucent image is drawn once.
    safe_cover_clip.size = Vector2(source.size.x, top + 1.0)

func _state_signature() -> String:
    return "%s:%s:%s:%s:%s:%s:%s:%s:%s" % [host.shell_route, host.active_language,
        host.known_games.hash(), host.selected_game.hash(), host._active_file_library().entries.hash(),
        host._active_file_library().current_directory, host.settings_draft.hash(), library_revision,
        host._game_library_is_loading()]

func sync_state() -> void:
    if not is_instance_valid(view):
        _ensure_view()
    if not is_instance_valid(view):
        return
    var signature := _state_signature()
    if signature != state_signature:
        state_signature = signature
        view.sync_state()

func _modal_child_entered(_child: Node) -> void:
    if modal_style_pending or not enabled:
        return
    modal_style_pending = true
    # Modal builders add the panel before its contents. Finish styling after
    # that synchronous construction, in the same frame and before drawing.
    _style_pending_modal.call_deferred()

func _style_pending_modal() -> void:
    modal_style_pending = false
    if enabled and is_instance_valid(view):
        view.sync_modal_style()

func mount_classic_switch(rows: Control) -> void:
    var row: Control = host._settings_action_row(
        text("界面版本", "Interface", "インターフェイス", "介面版本", "Interfaz"),
        text("试用 Astryx 界面，随时可以切回。", "Try Astryx. Switch back at any time.", "Astryx を試す。いつでも元に戻せます。", "試用 Astryx 介面，隨時可以切回。", "Prueba Astryx. Puedes volver cuando quieras."),
        text("切换到 Astryx", "Switch to Astryx", "Astryx に切り替える", "切換至 Astryx", "Cambiar a Astryx"),
        func():
            if not host._request_settings_navigation(Callable(self, "set_enabled").bind(true)):
                set_enabled(true)
    )
    row.name = "ShellInterfaceSwitch"
    host._add_settings_row(rows, row)

func set_enabled(value: bool, persist: bool = true) -> void:
    var previous := enabled
    enabled = value
    # The OS and next launch must follow a durable choice. Do not change the
    # launcher icon (or visible interface) if saving that choice failed.
    if persist and save_preferences() != OK:
        enabled = previous
        push_warning("Could not save shell interface preference")
        return
    draft_theme = theme_mode
    draft_background_effects = background_effects
    host._configure_mobile_window()
    host._reset_shell_scroll_drag()
    if enabled:
        library_revision += 1
        if host.shell_route == "settings":
            host._begin_settings_edit()
        var existing_view := is_instance_valid(view)
        _ensure_view()
        if existing_view:
            view.rebuild()
        state_signature = _state_signature()
    else:
        if is_instance_valid(view):
            view.hide()
        if is_instance_valid(backdrop):
            backdrop.hide()
        host.bg_rect.show()
        host.shell_content.show()
        host._rebuild_game_cards()
        host._rebuild_video_cards()
        host._fit_full_rects()
        if host.shell_route == "settings":
            host._begin_settings_edit()
            host._rebuild_settings_view()
        elif host.shell_route == "detail":
            host._show_detail(host.selected_game)
        # The classic palette may have changed while Astryx was active.
        if host.style_mode == host.STYLE_SYSTEM:
            host._sync_system_theme.call_deferred()
    if persist:
        _apply_app_icon()

func app_icon_texture() -> Texture2D:
    # Preview the draft in the UI; only saved choices update the system icon.
    return APP_ICON.texture(enabled, effective_theme() == "dark")

func _icon_platform() -> String:
    return OS.get_name()

func _apply_app_icon() -> void:
    var platform := _icon_platform()
    var follows_system: bool = theme_mode == "system" if enabled else host.style_mode == host.STYLE_SYSTEM
    # Even restoring the primary icon prompts on iOS. Leave the installed
    # icon alone in System mode, including on save, launch and shell changes.
    if platform == "iOS" and follows_system:
        return
    var system_icon := enabled and follows_system and platform != "Android"
    _set_launcher_icon(enabled and (theme_mode == "dark" or (system_icon and host.system_dark)))

func _set_launcher_icon(dark: bool) -> void:
    APP_ICON.apply(enabled, dark)

func is_dirty() -> bool:
    return bool(host.dirty_settings) or draft_theme != theme_mode or draft_background_effects != background_effects

func request_navigation(destination: Callable) -> bool:
    if host.shell_route != "settings" or not is_dirty():
        return false
    view.confirm_navigation(destination)
    return true

func handle_back() -> bool:
    return enabled and is_instance_valid(view) and view.handle_back()

func save_settings() -> bool:
    var previous := theme_mode
    var previous_effects := background_effects
    theme_mode = draft_theme
    background_effects = draft_background_effects
    if save_preferences() != OK:
        view.show_notice(text("界面偏好保存失败，请重试。", "Could not save interface preferences. Try again.", "設定を保存できませんでした。", "介面偏好儲存失敗，請重試。", "No se han podido guardar las preferencias de la interfaz. Vuelve a intentarlo."))
        theme_mode = previous
        background_effects = previous_effects
        return false
    host._save_settings_draft()
    host._begin_settings_edit()
    if enabled and previous != theme_mode:
        _apply_app_icon()
    view.rebuild(true)
    view.show_notice(text("更改已保存", "Changes saved", "変更を保存しました", "變更已儲存", "Cambios guardados"))
    return true

func discard_settings() -> void:
    draft_theme = theme_mode
    draft_background_effects = background_effects
    host._begin_settings_edit()
    view.rebuild(true)

func text(zh: String, en: String, ja: String, zh_hant: String, es: String = "") -> String:
    match String(host.active_language):
        "zh_hans": return zh
        "zh_hant": return zh_hant
        "ja": return ja if not ja.is_empty() else en
        "es": return es if not es.is_empty() else en
        _: return en
