extends Node

const Config := preload("res://scripts/game_render_config.gd")
const Locations := preload("res://scripts/game_save_locations.gd")
const LEGACY_BANK := "savedata"
const SCOPED_BANKS := ["artemis-saves", "savedata_rs", "savedata_zh", "save_chs"]
const BANK_PREFERENCES := "icloud_auto_sync_banks"
var host
var busy := false
var pending: Dictionary = {}
var pending_bank := ""
var continuation: Callable
var tracking := false
var was_running := false
var action := ""
var launch_started_msec := 0

func _ready() -> void:
    host = get_parent()

func supported() -> bool:
    return OS.get_name() == "iOS"

func _root(game: Dictionary) -> String:
    return String(host._game_runtime_root(String(game.get("path", "")))).trim_suffix("/")

func _configured_banks(game: Dictionary) -> Array[String]:
    var loaded := Config.read(_root(game))
    var saves = loaded.document.get("saves", {})
    var banks: Array[String] = []
    if loaded.error != OK or not saves is Dictionary:
        return banks
    var legacy = saves.get("icloud_auto_sync", false)
    if legacy is bool and legacy:
        banks.append(LEGACY_BANK)
    var preferences = saves.get(BANK_PREFERENCES, {})
    if preferences is Dictionary:
        for bank: String in SCOPED_BANKS:
            var enabled = preferences.get(bank, false)
            if enabled is bool and enabled:
                banks.append(bank)
    return banks

func _planned_launch(game: Dictionary) -> Dictionary:
    return host._resolve_launch(game) if host.has_method("_resolve_launch") else {}

func _save_route(game: Dictionary, launch: Dictionary) -> Dictionary:
    var root := _root(game)
    var player = host.player
    if root.is_empty() or player == null:
        return {}
    var runtime := String(launch.get("runtime", ""))
    if runtime == "qlie":
        var qlie_root := String(launch.get("root", root))
        if launch.get("host") == "unavailable" or qlie_root.is_empty():
            return {}
        return {"qlie_root": qlie_root, "game": root.get_file(), "bank": LEGACY_BANK}
    if not player.has_method("resolve_automatic_save_sync_route"):
        var location := Locations.launch_location(root, String(game.get("engine", "")), launch)
        var path := Locations.game_root_save_dir(location.root, location.engine)
        if location.engine in ["reallive", "siglus"]:
            path = String(Locations.resolve(location.root, location.engine, game).main.path)
        return {"path": path, "game": root.get_file(), "bank": LEGACY_BANK}
    var entry := String(launch.get("entry", ""))
    if entry.is_empty() or launch.get("host") == "unavailable":
        return {}
    return player.resolve_automatic_save_sync_route(ProjectSettings.globalize_path(root), String(launch.get("runtime", "")),
        ProjectSettings.globalize_path(entry), String(launch.get("engine_option", "")))

func enabled(game: Dictionary) -> bool:
    var banks := _configured_banks(game)
    return not banks.is_empty() and String(_save_route(game, _planned_launch(game)).get("bank", "")) in banks

func _settings_error(loaded: Dictionary) -> Error:
    if loaded.error != OK:
        return loaded.error
    var saves = loaded.document.get("saves", {})
    if not saves is Dictionary:
        return ERR_PARSE_ERROR
    var preferences = saves.get(BANK_PREFERENCES, {})
    if not preferences is Dictionary or not preferences.values().all(func(value): return value is bool):
        return ERR_PARSE_ERROR
    return OK

func _persist(game: Dictionary, bank: String, value: bool) -> Error:
    var loaded := Config.read(_root(game))
    var error := _settings_error(loaded)
    if error != OK:
        return error
    var document: Dictionary = loaded.document
    var saves: Dictionary = document.get("saves", {})
    if bank == LEGACY_BANK:
        saves["icloud_auto_sync"] = value
    else:
        var preferences: Dictionary = saves.get(BANK_PREFERENCES, {})
        preferences[bank] = value
        saves[BANK_PREFERENCES] = preferences
    document["saves"] = saves
    return Config.write_document(loaded.path, document, true)

func _refresh() -> void:
    var shell = host.get_node_or_null("ShellInterface")
    if shell != null and is_instance_valid(shell.view) and shell.enabled and shell.view.route == "detail":
        shell.view.rebuild(true)

func _notice(message: String) -> void:
    var shell = host.get_node_or_null("ShellInterface")
    if shell != null and is_instance_valid(shell.view) and shell.enabled:
        shell.view.show_notice(message)
    else:
        host._show_message(message)

func _native(operation: String, route: Dictionary = {}) -> bool:
    var player = host.player
    if player == null:
        return false
    var bank := String(route.get("bank", LEGACY_BANK))
    var path := String(route.get("path", ""))
    if route.has("qlie_root"):
        path = Locations.qlie_save_dir(String(route.qlie_root))
        if path.is_empty():
            return false
    var game := String(route.get("game", ""))
    if not route.is_empty() and player.has_method("native_cloud_save_sync_begin_routed"):
        return player.native_cloud_save_sync_begin_routed(operation, path, game, bank)
    return bank == LEGACY_BANK and player.has_method("native_cloud_save_sync_begin") and \
        player.native_cloud_save_sync_begin(operation, path, game)

func set_enabled(game: Dictionary, value: bool) -> void:
    if busy or _running() or host.game_storage_busy or not supported():
        return
    var transfer = host.get_node_or_null("GameSaveTransfer")
    if transfer != null and transfer.busy:
        return
    var route := _save_route(game, _planned_launch(game))
    if route.is_empty():
        _notice("iCloud Drive unavailable")
        _refresh()
        return
    if not value:
        var error := _persist(game, route.bank, false)
        if error == OK:
            _native("disable")
            tracking = false
        else:
            _notice(error_string(error))
        _refresh()
        return
    var error := _settings_error(Config.read(_root(game)))
    if error != OK:
        _notice(error_string(error))
        _refresh()
        return
    _begin("enable", game, route)

func prepare_start(game: Dictionary, after_sync: Callable) -> void:
    if busy:
        return
    var banks := _configured_banks(game) if supported() else []
    if banks.is_empty():
        after_sync.call({})
        return
    var launch := _planned_launch(game)
    var route := _save_route(game, launch)
    if String(route.get("bank", "")) not in banks:
        after_sync.call(launch)
        return
    continuation = after_sync.bind(launch)
    _begin("start", game, route)

func _begin(operation: String, game: Dictionary, route: Dictionary) -> void:
    pending = game.duplicate(true)
    pending_bank = route.bank
    action = operation
    if not _native(operation, route):
        continuation = Callable()
        _notice("iCloud Drive unavailable")
        _refresh()
        return
    busy = true
    _refresh()

func flush() -> void:
    if tracking:
        _native("flush")

func stop() -> void:
    if tracking:
        _native("stop")
        tracking = false
        was_running = false

func _running() -> bool:
    return host.game_running or host._is_tyrano_active() or host._is_renpy_active() or host._is_unity_active() or host._is_godot_guest_active()

func cancel_for_storage() -> void:
    if not supported():
        return
    continuation = Callable()
    tracking = false
    was_running = false
    if not _native("disable"):
        busy = false
        return
    action = "disable"
    busy = true
    while busy:
        await get_tree().process_frame

func _process(_delta: float) -> void:
    if not supported():
        return
    if tracking:
        if _running():
            was_running = true
        elif was_running or (Time.get_ticks_msec() - launch_started_msec > 1000 and host.cached_startup_state != host.STARTUP_RUNNING):
            # One frame after teardown also catches saves written on shutdown.
            stop()
    if host.player == null or not host.player.has_method("native_cloud_save_sync_take_result"):
        return
    var text := String(host.player.native_cloud_save_sync_take_result())
    if text.is_empty():
        return
    var result = JSON.parse_string(text)
    if not result is Dictionary:
        return
    if action == "disable":
        if result.get("status") == "disabled":
            busy = false
            action = ""
        return
    if result.get("status") == "sync_error":
        _notice("iCloud: " + String(result.get("error", "")))
        return
    if not busy:
        return
    busy = false
    if result.get("status") != "ready":
        continuation = Callable()
        _notice("iCloud: " + String(result.get("error", "")))
        _refresh()
        return
    if action == "enable":
        var error := _persist(pending, pending_bank, true)
        if error != OK:
            _native("disable")
            _notice(error_string(error))
    else:
        tracking = true
        was_running = false
        launch_started_msec = Time.get_ticks_msec()
        if continuation.is_valid():
            var resume := continuation
            continuation = Callable()
            resume.call()
    _refresh()
