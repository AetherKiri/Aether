extends SceneTree

const Suite := preload("res://tests/astryx_shell_test.gd")
const Icons := preload("res://scripts/ui/app_icon.gd")

class Host extends Suite.TestHost:
    var dark := false
    func _read_system_dark() -> bool:
        return dark

var app: Host
var shell: Suite.TestController
var failures := 0

func _initialize() -> void:
    _run.call_deferred()

func _check(ok: bool, message: String) -> void:
    if not ok:
        failures += 1
        push_error(message)

func _settle() -> void:
    for i in range(6):
        await process_frame

func _run() -> void:
    var fixture := DirAccess.create_temp("aether-theme")
    root.size = Vector2i(393, 852)
    root.content_scale_size = Vector2i.ZERO
    app = Host.new()
    app.cache_base = fixture.get_current_dir()
    app.active_language = app.LANG_ZH_HANS
    shell = Suite.TestController.new()
    shell.name = "ShellInterface"
    shell.preference_path = app.cache_base.path_join("theme.cfg")
    app.add_child(shell)
    root.add_child(app)
    await _settle()
    app._show_settings()
    shell.sync_state()
    shell.view.settings_detail = true
    shell.view.editing_setting = "theme"
    shell.view.rebuild()
    await _settle()
    var follow := shell.view.find_child("AstryxTheme_system", true, false) as Button
    _check(follow.text == "跟随系统" and follow.is_visible_in_tree(), "The phone theme editor offers Follow System")
    follow.pressed.emit()
    await _settle()
    _check(shell.is_dirty() and shell.theme_mode == "light", "Preview leaves the stored choice alone")
    app.dark = true
    app._system_theme_changed()
    await _settle()
    _check(shell.view.design.mode == "dark" and shell.draft_theme == "system", "The preview follows a live change")
    _check(shell.system_bar_color() == shell.view.design.color("surface"), "System bars use the resolved palette")
    _check(shell.app_icon_texture() == Icons.texture(true, true), "The in-app icon follows the preview")
    shell.discard_settings()
    _check(shell.view.design.mode == "light" and not shell.is_dirty(), "Cancel restores fixed light")
    shell.draft_theme = "system"
    _check(shell.save_settings(), "Follow System can be saved")
    var saved := ConfigFile.new()
    _check(saved.load(shell.preference_path) == OK and saved.get_value("shell", "theme") == "system", "Save the preference, not the current colors")
    shell.load_preferences()
    _check(shell.effective_theme() == "dark" and not shell.is_dirty(), "Reload resolves the saved choice")
    app._set_settings_draft_value("mock_enabled", not app.mock_enabled)
    app.dark = false
    app.watching_system_theme = true
    app._notification(Node.NOTIFICATION_APPLICATION_RESUMED)
    app.watching_system_theme = false
    await _settle()
    _check(shell.view.design.mode == "light" and shell.draft_theme == "system", "Resume also checks for changes")
    _check(app.dirty_settings and app.settings_draft.mock_enabled != app.mock_enabled, "A theme change preserves other edits")
    shell.discard_settings()
    var original: Control = shell.view.layout_root
    app._sync_system_theme()
    _check(shell.view.layout_root == original, "Duplicate notifications do not rebuild controls")
    app.shell_root.hide()
    app.dark = true
    app._sync_system_theme()
    _check(not app.shell_root.visible and shell.view.layout_root == original, "Do not interrupt a game")
    app.shell_root.show()
    await _settle()
    _check(shell.view.design.mode == "dark", "Returning to the library picks up the new appearance")
    shell.draft_theme = "light"
    shell.view.rebuild()
    original = shell.view.layout_root
    app.dark = false
    app._sync_system_theme()
    app.dark = true
    app._sync_system_theme()
    _check(shell.view.layout_root == original and shell.view.design.mode == "light", "Fixed previews ignore OS changes")

    shell.set_enabled(false, false)
    app._select_style_mode("system")
    app._save_settings_draft()
    await _settle()
    _check(app.style_mode == "system" and app.ui_tokens.mode == app.STYLE_DARK, "Classic resolves dark")
    app.dark = false
    app._system_theme_changed()
    await _settle()
    _check(app.style_mode == "system" and app.ui_tokens.mode == app.STYLE_CLASSIC, "Classic resolves light")
    _check(app.settings_view.visible and app.shell_route == "settings", "Classic stays in Settings")
    var selector = app._style_select()
    _check(selector.get_item_metadata(selector.selected_index) == "system", "Classic keeps Follow System selected")
    selector.free()
    app.queue_free()
    await process_frame
    print("SYSTEM_THEME_TEST failures=", failures)
    quit(0 if failures == 0 else 1)
