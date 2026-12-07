extends SceneTree
## Repeated tab navigation must not rescan or rebuild an unchanged game library.
const Suite = preload("res://tests/astryx_shell_test.gd")
const Library = preload("res://scripts/video_library.gd")

class NavigationHost extends Suite.TestHost:
    var refreshes := 0
    var import_refreshes := 0
    var classic_cards := 0
    var cover_loads := 0
    var classic_details := 0
    var runtime_probes := 0
    var ios_library := false
    var media_refreshes := 0

    func _mobile_runtime() -> bool:
        return true

    func _quit_app_for_go_back() -> void:
        push_error("Unexpected app exit while navigating within the shell")
        get_tree().quit(1)

    func _library_uses_refresh_action() -> bool:
        return ios_library

    func _refresh_file_library() -> void:
        media_refreshes += 1
        super._refresh_file_library()

    func _rebuild_detail_contents(game: Dictionary, hero: bool, content: bool) -> void:
        classic_details += 1
        super._rebuild_detail_contents(game, hero, content)

    func _game_runtime_kind(path: String) -> String:
        runtime_probes += 1
        return super._game_runtime_kind(path)

    func _refresh_games(inspect_imports: bool = false) -> void:
        refreshes += 1
        if inspect_imports:
            import_refreshes += 1
        super._refresh_games(inspect_imports)

    func _process(_delta: float) -> void:
        _fit_full_rects()

    func _game_card(game: Dictionary) -> Button:
        classic_cards += 1
        return super._game_card(game)

    func _load_cover_texture(game: Dictionary, target_size: Vector2i = Vector2i.ZERO, radius: int = 0, mipmaps: bool = false) -> Texture2D:
        cover_loads += 1
        return super._load_cover_texture(game, target_size, radius, mipmaps)

var host: NavigationHost
var controller: Suite.TestController
var fixture: DirAccess
var failures := 0

func _initialize() -> void:
    call_deferred("_run")

func _expect(ok: bool, message: String) -> void:
    if not ok:
        failures += 1
        push_error(message)

func _settle() -> void:
    await create_timer(0.22).timeout
    if controller != null and is_instance_valid(controller.view) and controller.view.page_tween != null:
        await create_timer(0.5).timeout
    for _frame in range(4):
        await process_frame

func _first_game() -> Node:
    return controller.view.find_child("AstryxGameCard", true, false)

func _step_page_transition(seconds: float) -> void:
    # CI can spend longer than 150 ms laying out the first three frames. Drive
    # the tween clock explicitly after layout instead of sampling wall time.
    var view = controller.view
    view.set_process(false)
    view.page_arm_frames = 0
    view.page_tween.pause()
    for _frame in range(3):
        await process_frame
    view.page_tween.custom_step(seconds)

func _check_return() -> void:
    var first_id := _first_game().get_instance_id()
    controller.view.scroll.scroll_vertical = 160
    await _settle()
    var offset: int = controller.view.scroll.scroll_vertical
    var before := [host.refreshes, host.classic_cards, host.cover_loads]
    controller.view.navigate("videos")
    await _settle()
    var start := Time.get_ticks_usec()
    controller.view.navigate("library")
    print("Astryx return with ", host.known_games.size(), " games: ", (Time.get_ticks_usec() - start) / 1000.0, " ms")
    await _settle()
    _expect(host.refreshes == before[0], "Tab navigation does not reload the game library")
    _expect(host.classic_cards == before[1], "Tab navigation does not rebuild hidden classic cards")
    _expect(host.cover_loads == before[2], "Returning to an unchanged library does not reload covers")
    _expect(_first_game().get_instance_id() == first_id, "Returning reuses the existing game controls, including after the state poll")
    _expect(controller.view.scroll.scroll_vertical == offset, "Returning preserves the library scroll position")

func _check_page_transitions() -> void:
    controller.view.navigate("library")
    host.ui_motion.reduced_motion = false
    await _settle()
    var library: Control = controller.view.layout_root
    var scroll: ScrollContainer = controller.view.scroll
    scroll.scroll_vertical = 120
    await _settle()
    var offset := scroll.scroll_vertical
    host._show_detail(host.known_games[0])
    _expect(controller.view.outgoing_page == library and library.visible,
        "Entering details retains the outgoing library for a crossfade")
    _expect(controller.view.page_stage.modulate.a < 0.01 and not controller.view.page_tween.is_running(),
        "Details begin transparent instead of flashing fully opaque")
    await _step_page_transition(0.08)
    _expect(controller.view.outgoing_stage.modulate.a > 0.0 and controller.view.outgoing_stage.modulate.a < 1.0,
        "The library visibly fades out before the detail fades in")
    _expect(is_equal_approx(controller.view.layout_root.modulate.a, 1.0),
        "Navigation and the background remain opaque during the content fade")
    await _step_page_transition(0.18)
    _expect(controller.view.page_stage.modulate.a > 0.0 and controller.view.page_stage.modulate.a < 1.0,
        "The detail opacity progresses through intermediate frames after the exit")
    controller.view.navigate("library")
    await _settle()
    _expect(controller.view.layout_root == library and scroll.scroll_vertical == offset,
        "Returning during the fade reuses the library and preserves its offset")
    _expect(controller.view.transition_blocker == null and controller.view.outgoing_page == null and is_equal_approx(library.modulate.a, 1.0),
        "A completed or interrupted transition leaves no input blocker or faded page")
    host._show_detail(host.known_games[0])
    await _settle()
    _expect(not library.visible, "The cached outgoing library is hidden after its fade")
    controller.view.navigate("library")
    controller.view.navigate("settings")
    await _settle()
    _expect(controller.view.transition_blocker == null and controller.view.outgoing_page == null,
        "Another navigation cancels the crossfade cleanly")
    host.ui_motion.reduced_motion = true
    controller.view.navigate("library")
    host._show_detail(host.known_games[0])
    _expect(controller.view.transition_blocker == null and is_equal_approx(controller.view.layout_root.modulate.a, 1.0),
        "Reduced motion switches pages immediately")
    controller.view.navigate("library")
    await _settle()

func _check_settings_slide() -> void:
    root.size = Vector2i(393, 852)
    controller.view.navigate("settings")
    await _settle()
    host.ui_motion.reduced_motion = false
    var nav: Control = controller.view.find_child("AstryxBottomNav", true, false)
    var nav_rect := nav.get_global_rect()
    _button("AstryxSection_render").pressed.emit()
    var incoming: Control = controller.view.page_stage
    _expect(incoming.position.x > 300 and controller.view.outgoing_stage.position.x == 0,
        "Portrait settings details begin to the right of the category menu")
    await _step_page_transition(0.16)
    _expect(incoming.position.x > 0 and incoming.position.x < 300 and controller.view.outgoing_stage.position.x < 0,
        "Settings pages move horizontally through intermediate positions")
    var current_nav: Control = controller.view.layout_root.find_child("AstryxBottomNav", true, false)
    _expect(current_nav.get_global_rect().is_equal_approx(nav_rect) and is_equal_approx(current_nav.modulate.a, 1.0),
        "Bottom navigation stays fixed and opaque during the page slide")
    controller.view.page_tween.play()
    await _settle()
    controller.view.handle_back()
    _expect(controller.view.page_stage.position.x < -300,
        "Returning brings the category menu back from the left")
    await _settle()
    _expect(is_zero_approx(controller.view.page_stage.position.x) and controller.view.transition_blocker == null,
        "The completed slide restores normal geometry and input")
    _button("AstryxSection_render").pressed.emit()
    controller.view.handle_back()
    root.size = Vector2i(1194, 834)
    await _settle()
    _expect(controller.view.page_tween == null and controller.view.outgoing_stage == null,
        "Rotation and an interrupted back transition leave no retired settings page")
    host.ui_motion.reduced_motion = true
    controller.view.navigate("library")
    await _settle()

func _check_refresh_rotation() -> void:
    host.ios_library = true
    host.ui_motion.reduced_motion = false
    controller.view.rebuild()
    await _settle()
    var refresh := _button("AstryxRefresh")
    var icon := refresh.find_child("AstryxRefreshIcon", true, false) as TextureRect
    var before := host.refreshes
    var import_refreshes_before := host.import_refreshes
    refresh.pressed.emit()
    refresh.pressed.emit()
    await create_timer(0.15).timeout
    _expect(host.refreshes == before + 1, "Refresh stays functional and coalesces repeated taps during its feedback")
    _expect(host.import_refreshes == import_refreshes_before + 1, "An explicit iOS refresh inspects imports once")
    _expect(icon.rotation > 0 and icon.rotation < TAU, "The refresh icon rotates independently of its label")
    await create_timer(0.5).timeout
    _expect(is_zero_approx(icon.rotation) and is_zero_approx(refresh.rotation), "A full turn resets the icon while the button stays upright")
    host.ios_library = false
    host.ui_motion.reduced_motion = true
    controller.view.rebuild()
    await _settle()

func _check_updates() -> void:
    controller.view.navigate("flash")
    await _settle()
    var before := host.classic_cards
    host.known_games[0]["name"] = "Updated library title"
    host._refresh_games()
    _expect(host.classic_cards == before, "Data refresh does not build the hidden classic library")
    controller.view.navigate("library")
    await _settle()
    _expect(_first_game().accessibility_name == "Updated library title", "Changes made while away invalidate the cached library")
    await _check_return()
    var first_id := _first_game().get_instance_id()
    controller.view.navigate("videos")
    await _settle()
    # An explicit refresh also picks up disk-only changes (e.g. a replaced
    # cover) even when the library metadata has not changed.
    host._refresh_games()
    controller.view.navigate("library")
    await _settle()
    _expect(_first_game().get_instance_id() != first_id, "Explicit refresh invalidates unchanged metadata")
    controller.view.navigate("videos")
    host.known_games.pop_back()
    host._refresh_games()
    controller.view.navigate("library")
    await _settle()
    _expect(controller.view.find_child("AstryxLibraryGrid", true, false).get_child_count() == host.known_games.size(),
        "Removed entries do not survive in the cached library")
    controller.set_library_display("list")
    await _settle()
    var row := controller.view.find_child("AstryxGameRow", true, false)
    _expect(row != null, "Changing display mode replaces cached cards with rows")
    var row_id: int = row.get_instance_id()
    controller.view.navigate("videos")
    await _settle()
    controller.view.navigate("library")
    await _settle()
    _expect(controller.view.find_child("AstryxGameRow", true, false).get_instance_id() == row_id,
        "The list display is also reused")
    controller.view.navigate("videos")
    root.size = Vector2i(1194, 834)
    controller.draft_theme = "dark"
    await _settle()
    controller.view.navigate("library")
    await _settle()
    _expect(not controller.view.phone, "Returning after rotation uses the current layout")
    _expect(controller.view.find_child("AstryxGameRow", true, false).get_instance_id() != row_id,
        "Layout/theme changes invalidate retained controls")

func _check_modal_first_frame() -> void:
    # The first frame must not depend on the presenter's 150 ms state poll.
    controller.set_process(false)
    for mode in ["game", "video", "flash"]:
        host.home_library_mode = mode
        if mode == "game":
            host._show_import_picker()
        else:
            host._show_video_import_picker()
        await process_frame
        var dialog := host.active_modal_dialog
        var surface := dialog.get_theme_stylebox("panel") as StyleBoxFlat
        _expect(surface.bg_color.is_equal_approx(controller.view.design.color("surface")),
            mode + " import uses Astryx on its first frame")
        for button in dialog.find_children("*", "Button", true, false):
            _expect(button.get_theme_font("font") == controller.view.design.bold,
                mode + " import buttons have their final font before drawing")
        host._dismiss_modal()
        await _settle()
    controller.set_process(true)

func _button(name_value: String) -> Button:
    return controller.view.layout_root.find_child(name_value, true, false) as Button

func _check_detail_entry() -> void:
    var library_id := _first_game().get_instance_id()
    host.text_runtime = "yuris"
    var previous := [host.classic_details, host.runtime_probes]
    controller.set_process(false)
    host._open_game_detail_with_iap(host.known_games[0])
    _expect(controller.view.route == "detail", "Opening details updates the presenter without waiting for its state poll")
    _expect(host.classic_details == previous[0], "Opening Astryx details does not build a hidden classic page")
    _expect(host.runtime_probes - previous[1] == 1, "Text, launch and cache fields share one runtime detection")
    var launch := _button("AstryxLaunchGame")
    var launch_id := launch.get_instance_id() if launch != null else 0
    _expect(launch_id != 0, "Detail actions are available immediately")
    controller.set_process(true)
    await _settle()
    _expect(_button("AstryxLaunchGame").get_instance_id() == launch_id, "The next poll does not rebuild the detail actions")
    host._handle_go_back_request()
    await _settle()
    _expect(host.shell_route == "library" and _first_game().get_instance_id() == library_id,
        "System Back from details restores the cached library")
    var imported_game: Dictionary = host.known_games[0].duplicate()
    imported_game["engine"] = "advhd"
    var probes := host.runtime_probes
    host._open_game_detail_with_iap(imported_game)
    await _settle()
    _expect(host.runtime_probes == probes, "An identified game opens without scanning the game directory")
    var cover := controller.view.detail_cover as Control
    var info := _button("AstryxDetailSection_information")
    var cache := _button("AstryxClearGameCache")
    var loads := host.cover_loads
    var was_open: bool = controller.view.expanded_details.information
    info.pressed.emit()
    _expect(controller.view.expanded_details.information != was_open, "The selected detail section toggles")
    _button("AstryxDetailSection_information").pressed.emit()
    await _settle()
    _expect(controller.view.expanded_details.information == was_open, "The same section can be reopened")
    _expect(host.runtime_probes == probes and host.cover_loads == loads, "Toggling does not inspect archives or reload the cover")
    _expect(is_instance_valid(cover) and controller.view.detail_cover == cover and is_instance_valid(cache) and _button("AstryxClearGameCache") == cache,
        "Unrelated cover and cache controls survive the toggle")
    controller.set_enabled(false, false)
    _expect(host.detail_view.is_visible_in_tree() and host.detail_scroll.get_child_count() > 0,
        "Switching to classic builds and shows its detail page on demand")
    controller.set_enabled(true, false)
    controller.view.navigate("library")
    host.text_runtime = ""
    await _settle()

func _swipe_back() -> void:
    var touch := InputEventScreenTouch.new()
    touch.index = 3
    touch.position = Vector2(8, 300)
    touch.pressed = true
    _expect(host._handle_mobile_edge_back_input(touch), "The edge gesture starts inside the settings subpage")
    var drag := InputEventScreenDrag.new()
    drag.index = 3
    drag.position = Vector2(158, 305)
    drag.relative = Vector2(150, 5)
    host._handle_mobile_edge_back_input(drag)
    touch = InputEventScreenTouch.new()
    touch.index = 3
    touch.position = drag.position
    host._handle_mobile_edge_back_input(touch)

func _check_settings_back() -> void:
    for narrow in [[Vector2i(393, 852), false], [Vector2i(834, 1194), true]]:
        root.size = narrow[0]
        controller.view.sidebar_expanded = narrow[1]
        controller.view.navigate("settings")
        await _settle()
        _button("AstryxSection_render").pressed.emit()
        host._handle_go_back_request()
        _expect(host.shell_route == "settings" and not controller.view.settings_detail,
            "System Back returns from Display to the settings list")
        _button("AstryxSection_render").pressed.emit()
        var resolution := "original" if host.settings_draft.output_resolution != "original" else "1080p"
        controller.view._set_value("output_resolution", resolution)
        _swipe_back()
        _expect(host.shell_route == "settings" and not controller.view.settings_detail,
            "Edge swipe returns one settings level")
        _expect(host.dirty_settings and host.settings_draft.output_resolution == resolution,
            "Returning to the settings list preserves unsaved changes")
        host._handle_go_back_request()
        _expect(host.shell_route == "settings" and host.modal_layer.visible,
            "Leaving the settings root still asks about unsaved changes")
        host._handle_go_back_request()
        await _settle()
        _expect(not host.modal_layer.visible and host.shell_route == "settings",
            "Back dismisses the modal before navigating the page")
        controller.discard_settings()
        controller.view.navigate("library")
        await _settle()
    root.size = Vector2i(1194, 834)
    controller.view.sidebar_expanded = false
    controller.view.navigate("settings")
    await _settle()
    host._handle_go_back_request()
    await _settle()
    _expect(host.shell_route == "library", "Wide settings already show the list, so Back leaves settings")

func _check_ios_library_actions() -> void:
    var games := host.known_games.duplicate()
    host.known_games.clear()
    host._refresh_games()
    host.ios_library = true
    root.size = Vector2i(393, 852)
    for destination in ["library", "videos", "flash"]:
        controller.view.navigate(destination)
        controller.view.rebuild()
        await _settle()
        _expect(_button("AstryxImport") == null, "iOS does not offer import: " + destination)
        var refresh := _button("AstryxRefresh")
        var empty := _button("AstryxEmptyLibraryAction")
        _expect(refresh != null and refresh.text == "刷新", "iOS header offers Refresh: " + destination)
        _expect(empty != null and empty.text == "刷新", "iOS empty state offers Refresh: " + destination)
        var before := host.refreshes if destination == "library" else host.media_refreshes
        if refresh != null:
            refresh.pressed.emit()
        # The first refresh may replace an empty-state control.
        empty = _button("AstryxEmptyLibraryAction")
        if empty != null:
            empty.pressed.emit()
        var after := host.refreshes if destination == "library" else host.media_refreshes
        _expect(after == before + 2 and not host.modal_layer.visible,
            "Both iOS actions refresh without opening a picker: " + destination)
    host.ios_library = false
    host.known_games.assign(games)
    host._refresh_games()
    controller.view.navigate("library")
    await _settle()
    _expect(_button("AstryxImport") != null, "Other platforms retain Import")
    _button("AstryxImport").pressed.emit()
    _expect(host.modal_layer.visible, "Import still opens the picker on other platforms")
    host._dismiss_modal()

func _check_sidebar_transition() -> void:
    controller.set_library_display("cards")
    host.ui_motion.reduced_motion = false
    await create_timer(0.35).timeout
    controller.view.scroll.scroll_vertical = 160
    for _direction in range(2):
        var first := _first_game()
        var card_id := first.get_instance_id()
        var page_id: int = controller.view.layout_root.get_instance_id()
        var cover_loads := host.cover_loads
        var widths: Array[float] = [first.size.x]
        var stable_controls := true
        var opaque := true
        controller.view._toggle_sidebar()
        # Sample a fixed timeline so CI scheduling cannot turn a smooth tween
        # into a one-frame jump in the test. Containers settle between samples.
        var transition: Tween = controller.view.sidebar_tween
        transition.pause()
        while controller.view.sidebar_animating:
            transition.custom_step(1.0 / 60.0)
            await process_frame
            await process_frame
            var current := _first_game()
            stable_controls = stable_controls and current.get_instance_id() == card_id \
                and controller.view.layout_root.get_instance_id() == page_id
            var grid: Control = controller.view.find_child("AstryxLibraryGrid", true, false)
            opaque = opaque and is_equal_approx(grid.modulate.a, 1.0)
            widths.append(current.size.x)
        await _settle()
        _expect(stable_controls and _first_game().get_instance_id() == card_id,
            "Sidebar animation keeps the existing page and cards, including its final frame")
        _expect(opaque, "Sidebar resizing never restarts the grid entrance fade")
        _expect(host.cover_loads == cover_loads, "Sidebar resizing does not reload cover textures")
        _expect(controller.view.scroll.scroll_vertical == 160, "Sidebar resizing retains the library scroll position")
        var distance := absf(widths.back() - widths.front())
        var largest_step := 0.0
        for index in range(1, widths.size()):
            largest_step = maxf(largest_step, absf(widths[index] - widths[index - 1]))
        _expect(widths.size() >= 3 and distance > 20 and largest_step < distance * 0.6,
            "Card widths change continuously across the sidebar transition")
        var cover: Control = _first_game().find_child("AstryxCardCover", true, false)
        _expect(absf(cover.size.y - _first_game().size.x * 0.75) < 1,
            "The existing cover follows the card width without an end-of-animation size jump")
    controller.view._toggle_sidebar()
    await create_timer(0.06).timeout
    var interrupted_width: float = controller.view.sidebar_width
    controller.view._toggle_sidebar()
    _expect(is_equal_approx(controller.view.sidebar_width, interrupted_width),
        "Reversing the sidebar starts from its current width")
    await _settle()
    _expect(not controller.view.sidebar_expanded and is_equal_approx(controller.view.sidebar_width, 64),
        "Rapid toggles settle at the last requested state")
    controller.view._toggle_sidebar()
    controller.view.navigate("videos")
    await _settle()
    _expect(controller.view.route == "videos" and not controller.view.sidebar_animating,
        "Navigating during the animation cancels callbacks for the retired rail")
    controller.view.navigate("library")
    await _settle()
    host.ui_motion.reduced_motion = true
    controller.view._toggle_sidebar()
    host._open_game_detail_with_iap(host.known_games[0])
    await _settle()
    # Crossing the detail breakpoint must also retain the artwork and fields.
    root.size = Vector2i(834, 1194)
    await _settle()
    var detail_id: int = controller.view.detail_cover.get_instance_id()
    var cover_loads := host.cover_loads
    host.ui_motion.reduced_motion = false
    controller.view._toggle_sidebar()
    await _settle()
    _expect(controller.view.detail_cover.get_instance_id() == detail_id and host.cover_loads == cover_loads,
        "Detail resizing reflows the existing cover across its narrow breakpoint")
    _expect(controller.view.detail_layout is VBoxContainer, "The narrower detail pane uses a vertical layout")
    controller.view._toggle_sidebar()
    await _settle()
    _expect(controller.view.detail_cover.get_instance_id() == detail_id and controller.view.detail_layout is HBoxContainer,
        "Widening details restores columns without replacing the cover")
    host.ui_motion.reduced_motion = true
    root.size = Vector2i(1194, 834)
    controller.view.navigate("library")
    await _settle()

func _check_background_effects() -> void:
    host.ui_motion.reduced_motion = false
    controller.view.rebuild()
    await _settle()
    var field: Control = controller.view.background_effect
    var field_id := field.get_instance_id()
    _expect(field.is_visible_in_tree() and field.is_processing(), "The background animates when the shell is visible")
    _expect(field.mouse_filter == Control.MOUSE_FILTER_IGNORE, "The background never intercepts library touches")
    controller.view.navigate("settings")
    await _settle()
    _button("AstryxSection_interface").pressed.emit()
    await _settle()
    _button("AstryxSetting_background_effects").button_pressed = false
    _expect(controller.is_dirty() and not field.visible and not field.is_processing(), "Turning effects off previews immediately and stops animation")
    controller.discard_settings()
    _expect(not controller.is_dirty() and field.visible, "Cancel restores the saved background preference")
    _button("AstryxSetting_background_effects").button_pressed = false
    _expect(controller.save_settings(), "The background preference can be saved")
    var reloaded := Suite.TestController.new()
    reloaded.preference_path = controller.preference_path
    reloaded.load_preferences()
    _expect(not reloaded.background_effects and not reloaded.draft_background_effects, "Disabling effects survives a fresh preference load")
    reloaded.free()
    _button("AstryxSetting_background_effects").button_pressed = true
    controller.discard_settings()
    _expect(not field.visible, "Canceling an enabled preview restores the saved disabled state")
    _button("AstryxSetting_background_effects").button_pressed = true
    _expect(controller.save_settings(), "Effects can be re-enabled")
    controller.view.navigate("library")
    await _settle()
    controller.view.navigate("videos")
    controller.view.navigate("library")
    await _settle()
    _expect(controller.view.background_effect.get_instance_id() == field_id,
        "Settings rebuilds and cached-library navigation reuse one background")
    _expect(controller.view.find_children("AstryxBackgroundEffect", "Control", true, false).size() == 1,
        "Cached pages do not leave duplicate background renderers")
    host.shell_root.hide()
    _expect(not field.is_processing(), "Hiding the shell for gameplay stops background work")
    host.shell_root.show()
    _expect(field.is_processing(), "Returning to the shell resumes background work")
    field.notification(Node.NOTIFICATION_APPLICATION_FOCUS_OUT)
    _expect(not field.is_processing(), "Leaving the foreground suspends background work")
    field.notification(Node.NOTIFICATION_APPLICATION_FOCUS_IN)
    _expect(field.is_processing(), "Returning to the foreground resumes background work")
    host.ui_motion.reduced_motion = true
    controller.view.rebuild()
    _expect(not field.visible and not field.is_processing(), "Reduced motion disables decorative animation")

func _run() -> void:
    create_timer(60).timeout.connect(func(): quit(1))
    root.size = Vector2i(393, 852)
    root.content_scale_size = Vector2i.ZERO
    fixture = DirAccess.create_temp("aether-astryx-navigation")
    var base := fixture.get_current_dir()
    host = NavigationHost.new()
    host.active_language = host.LANG_ZH_HANS
    var cover := Image.create(24, 36, false, Image.FORMAT_RGB8)
    cover.fill(Color.DARK_CYAN)
    var path := base.path_join("cover.png")
    cover.save_png(path)
    for index in range(200):
        var game_path := base.path_join(str(index))
        DirAccess.make_dir_recursive_absolute(game_path)
        host.known_games.append({"name": "Navigation fixture %03d" % index, "path": game_path, "type": "Directory", "coverPath": path})
    host.video_library = Library.new(base.path_join("videos.json"), base.path_join("hidden.json"))
    host.flash_library = Library.new(base.path_join("flash.json"), base.path_join("flash-hidden.json"), ["swf"])
    controller = Suite.TestController.new()
    controller.name = "ShellInterface"
    controller.preference_path = base.path_join("interface.cfg")
    host.add_child(controller)
    root.add_child(host)
    controller.set_enabled(true, false)
    await _settle()
    await _check_detail_entry()
    await _check_settings_back()
    await _check_ios_library_actions()
    await _check_return()
    await _check_updates()
    await _check_modal_first_frame()
    await _check_sidebar_transition()
    await _check_background_effects()
    await _check_page_transitions()
    await _check_settings_slide()
    await _check_refresh_rotation()
    controller.set_enabled(false, false)
    _expect(host.game_list.get_child_count() == host.known_games.size(), "Switching to classic restores its current library")
    var title_visible := false
    for label in host.game_list.get_child(0).find_children("*", "Label", true, false):
        title_visible = title_visible or label.text == "Updated library title"
    _expect(title_visible, "Classic cards reflect changes made in Astryx")
    host.queue_free()
    await process_frame
    print("Astryx navigation failures: ", failures)
    quit(0 if failures == 0 else 1)
