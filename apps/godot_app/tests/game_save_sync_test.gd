extends SceneTree

const Config := preload("res://scripts/game_render_config.gd")

class Player extends Node:
    var result := ""
    var calls: Array = []
    func native_cloud_save_sync_begin(action: String, path: String, game: String) -> bool:
        calls.append([action, path, game])
        return true
    func native_cloud_save_sync_take_result() -> String:
        var value := result
        result = ""
        return value

class RoutedPlayer extends Player:
    var available := true
    var inspected: Array = []
    var scoped_bank := ""
    func resolve_automatic_save_sync_route(game_root: String, runtime: String, entry: String, option: String) -> Dictionary:
        inspected.append([game_root, runtime, entry, option])
        if not available:
            return {}
        if not scoped_bank.is_empty():
            return {"path": game_root.path_join(scoped_bank), "game": game_root.get_file(), "bank": scoped_bank}
        var automatic := entry == game_root and option == "auto"
        return {"path": game_root.path_join("Save" if automatic else "savedata"),
            "game": game_root.get_file(), "bank": "artemis-saves" if automatic else "savedata"}
    func native_cloud_save_sync_begin_routed(action: String, path: String, game: String, bank: String) -> bool:
        calls.append([action, path, game, bank])
        return true

class Host extends Node:
    const STARTUP_RUNNING := 1
    var game_running := false
    var game_storage_busy := false
    var cached_startup_state := 0
    var tyrano := false
    var godot_guest := false
    var launches := 0
    var launch_route: Dictionary
    var detected_engines := {}
    var startup_overrides := {}
    var runtime := "kirikiri"
    var runtime_root := ""
    var player: Player
    func _init(routed: bool = false) -> void:
        player = RoutedPlayer.new() if routed else Player.new()
    func _game_runtime_root(path: String) -> String:
        return path
    func _game_runtime_kind(path: String) -> String:
        return String(detected_engines.get(path, "kirikiri"))
    func _game_runtime_kind_for_launch(path: String, startup_script: String) -> String:
        if not startup_script.is_empty() and startup_script == startup_overrides.get(path):
            return "qlie"
        return _game_runtime_kind(path)
    func _is_tyrano_active() -> bool:
        return tyrano
    func _is_renpy_active() -> bool:
        return false
    func _is_unity_active() -> bool:
        return false
    func _is_godot_guest_active() -> bool:
        return godot_guest
    func _resolve_launch(game: Dictionary) -> Dictionary:
        var path := String(game.path)
        var selected := String(game.get("launchFile", ""))
        var game_root := path if runtime_root.is_empty() else runtime_root
        var startup := String(game.get("startupScript", ""))
        var entry := game_root if selected.is_empty() else game_root.path_join(selected)
        if game.get("engine") == "qlie" or _game_runtime_kind_for_launch(path, startup) == "qlie":
            return {"host": "legacy", "runtime": "qlie", "root": game_root,
                "engine_option": "qlie", "entry": entry, "startup_script": startup}
        return {"host": "legacy", "runtime": runtime, "root": game_root, "engine_option": "auto", "entry": entry}
    func launch(route: Dictionary) -> void:
        launches += 1
        game_running = true
        launch_route = route

class Service extends "res://scripts/game_save_sync.gd":
    var notices: Array[String] = []
    func supported() -> bool:
        return true
    func _refresh() -> void:
        pass
    func _notice(message: String) -> void:
        notices.append(message)

func _initialize() -> void:
    call_deferred("run")

func check_routed_banks(path: String) -> void:
    var game := {"name": "Mixed Artemis", "path": path.path_join("mixed"), "launchFile": ""}
    var location := String(game.path)
    DirAccess.make_dir_recursive_absolute(location)
    var saved := Config.read(location)
    var rendering := {"frame_enhancement_kind": "preset", "frame_enhancement_custom_chain": ["fxaa"]}
    assert(Config.write_document(saved.path, {"saves": {"icloud_auto_sync": true,
        "icloud_auto_sync_banks": {"future-bank": true}}, "unrelated": 7, "rendering": rendering}, true) == OK)
    var host := Host.new(true)
    var player := host.player as RoutedPlayer
    root.add_child(host)
    host.add_child(player)
    var service := Service.new()
    host.add_child(service)
    assert(not service.enabled(game)) # Old opt-in applies only to savedata.
    service.set_enabled(game, true)
    assert(service.busy and player.inspected.back() == [location, "kirikiri", location, "auto"])
    assert(player.calls.back() == ["enable", location.path_join("Save"), "mixed", "artemis-saves"])
    game.launchFile = "data.xp3" # A late result still enables the originally selected bank.
    player.result = '{"status":"ready"}'
    service._process(0)
    var document: Dictionary = Config.read(location).document
    assert(document.saves.icloud_auto_sync == true and document.unrelated == 7 and document.rendering == rendering)
    assert(document.saves.icloud_auto_sync_banks == {"artemis-saves": true, "future-bank": true})
    service.set_enabled(game, false)
    document = Config.read(location).document
    assert(document.saves.icloud_auto_sync == false and document.saves.icloud_auto_sync_banks["artemis-saves"] == true)
    assert(not service.enabled(game))
    game.launchFile = ""
    service.prepare_start(game, host.launch)
    assert(service.busy and player.calls.back() == ["start", location.path_join("Save"), "mixed", "artemis-saves"])
    game.launchFile = "data.xp3"
    player.result = '{"status":"ready"}'
    service._process(0)
    assert(host.launches == 1 and host.launch_route.entry == location)
    service.stop()
    host.game_running = false
    player.available = false
    game.launchFile = ""
    var calls := player.calls.size()
    service.prepare_start(game, host.launch)
    assert(host.launches == 2 and player.calls.size() == calls) # Unsupported scope still launches.
    host.game_running = false
    player.available = true
    document.saves.icloud_auto_sync_banks["artemis-saves"] = "true"
    assert(Config.write_document(saved.path, document, true) == OK and not service.enabled(game))
    service.set_enabled(game, true)
    assert(not service.busy and player.calls.size() == calls)
    game.launchFile = "data.xp3"
    service.set_enabled(game, true)
    assert(not service.busy and player.calls.size() == calls)
    assert(Config.read(location).document == document)
    document.saves.icloud_auto_sync_banks = [true]
    assert(Config.write_document(saved.path, document, true) == OK)
    service.set_enabled(game, false)
    assert(player.calls.size() == calls and Config.read(location).document == document)
    host.free()

func check_visualarts_banks(path: String) -> void:
    var game := {"name": "VisualArts", "path": path.path_join("visualarts")}
    var location := String(game.path)
    DirAccess.make_dir_recursive_absolute(location)
    var config := Config.read(location)
    assert(Config.write_document(config.path, {"saves": {"icloud_auto_sync": true}}, true) == OK)
    var host := Host.new(true)
    var player := host.player as RoutedPlayer
    root.add_child(host)
    host.add_child(player)
    var service := Service.new()
    host.add_child(service)
    var expected := {}
    for bank: String in ["savedata_rs", "savedata_zh", "save_chs"]:
        player.scoped_bank = bank
        assert(not service.enabled(game))
        var calls := player.calls.size()
        var launches := host.launches
        service.prepare_start(game, host.launch)
        assert(not service.busy and host.launches == launches + 1 and player.calls.size() == calls)
        host.game_running = false
        service.set_enabled(game, true)
        assert(player.calls.back() == ["enable", location.path_join(bank), "visualarts", bank])
        player.result = '{"status":"ready"}'
        service._process(0)
        assert(service.enabled(game))
        expected[bank] = true
    player.scoped_bank = "savedata_rs"
    service.set_enabled(game, false)
    expected["savedata_rs"] = false
    var saves: Dictionary = Config.read(location).document.saves
    assert(saves.icloud_auto_sync and saves.icloud_auto_sync_banks == expected)
    host.free()

func check_routed_qlie_bank(path: String) -> void:
    var location := path.path_join("QLIE-routed")
    var bank := location.path_join("SaveData")
    DirAccess.make_dir_recursive_absolute(location)
    var host := Host.new(true)
    var player := host.player as RoutedPlayer
    root.add_child(host)
    host.add_child(player)
    var service := Service.new()
    host.add_child(service)
    var game := {"path": location, "engine": "kirikiri", "startupScript": "Script/alternate.s"}
    host.startup_overrides[location] = game.startupScript
    var settings := Config.read(location)
    assert(Config.write_document(settings.path, {"saves": {"icloud_auto_sync": true}}, true) == OK)
    assert(service.enabled(game) and not DirAccess.dir_exists_absolute(bank))
    service.set_enabled(game, true)
    assert(service.busy and DirAccess.dir_exists_absolute(bank))
    assert(player.calls.back() == ["enable", bank, "QLIE-routed", "savedata"])
    player.result = '{"status":"ready"}'
    service._process(0)
    assert(Config.read(location).document.saves == {"icloud_auto_sync": true})
    service.prepare_start(game, host.launch)
    assert(service.busy and player.calls.back() == ["start", bank, "QLIE-routed", "savedata"])
    game.startupScript = ""
    player.result = '{"status":"ready"}'
    service._process(0)
    assert(service.tracking and host.launches == 1)
    assert(host.launch_route.runtime == "qlie" and host.launch_route.root == location)
    assert(host.launch_route.startup_script == "Script/alternate.s")
    service.stop()
    host.free()

func run() -> void:
    var fixture := DirAccess.create_temp("aether-save-sync")
    var path := fixture.get_current_dir()
    var game := {"name": "Display name", "path": path.path_join("游戏一")}
    var other := {"name": "Other", "engine": "qlie", "path": path.path_join("游戏二")}
    DirAccess.make_dir_recursive_absolute(game.path)
    var qlie_saves := String(other.path).path_join("SaveData")
    DirAccess.make_dir_recursive_absolute(qlie_saves)
    var host := Host.new()
    host.detected_engines[other.path] = "qlie"
    host.add_child(host.player)
    root.add_child(host)
    var service := Service.new()
    host.add_child(service)
    assert(not service.enabled(game))
    service.set_enabled(game, true)
    assert(service.busy and not service.enabled(game))
    assert(host.player.calls.back() == ["enable", String(game.path).path_join("savedata"), "游戏一"])
    host.player.result = JSON.stringify({"status": "error", "error": "Offline"})
    service._process(0)
    assert(not service.busy and not service.enabled(game))
    service.set_enabled(game, true)
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    assert(service.enabled(game) and not service.enabled(other))
    service.prepare_start(game, host.launch)
    assert(host.launches == 0)
    service.prepare_start(other, host.launch)
    assert(host.launches == 0) # cannot bypass a pending download
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    assert(host.launches == 1 and service.tracking)
    service._process(0)
    service.flush()
    assert(host.player.calls.back()[0] == "flush")
    host.game_running = false
    service._process(0)
    assert(not service.tracking and host.player.calls.back()[0] == "stop")
    # Web runtimes also keep the watcher alive and flush on close.
    service.tracking = true
    service.was_running = false
    host.tyrano = true
    service._process(0)
    assert(service.was_running)
    host.tyrano = false
    service._process(0)
    assert(not service.tracking)
    service.tracking = true
    service.was_running = false
    host.godot_guest = true
    service._process(0)
    assert(service.was_running)
    host.godot_guest = false
    service._process(0)
    assert(not service.tracking)
    service.set_enabled(game, false)
    assert(not service.enabled(game))
    for entry: Dictionary in [other, {"path": other.path, "engine": "kirikiri"}, {"path": other.path}]:
        service.set_enabled(entry, true)
        assert(host.player.calls.back() == ["enable", qlie_saves, "游戏二"])
        host.player.result = JSON.stringify({"status": "ready"})
        service._process(0)
        service.prepare_start(entry, host.launch)
        assert(host.player.calls.back() == ["start", qlie_saves, "游戏二"])
        host.player.result = JSON.stringify({"status": "ready"})
        service._process(0)
        assert(service.tracking)
        service.stop()
        host.game_running = false
        service.set_enabled(entry, false)
        assert(host.player.calls.back() == ["disable", "", ""])
    host.detected_engines.erase(other.path)
    var override_game := {"path": other.path, "engine": "kirikiri", "startupScript": "Script/alternate.s"}
    host.startup_overrides[other.path] = override_game.startupScript
    service.set_enabled(override_game, true)
    assert(host.player.calls.back() == ["enable", qlie_saves, "游戏二"])
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    service.prepare_start(override_game, host.launch)
    assert(host.player.calls.back() == ["start", qlie_saves, "游戏二"])
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    service.stop()

    # A game imported before RealLive detection can still be listed as Siglus.
    var reallive := {"path": path.path_join("RealLive"), "engine": "siglus"}
    host.runtime_root = String(reallive.path).path_join("game-files")
    DirAccess.make_dir_recursive_absolute(host.runtime_root)
    var reallive_config := Config.read(String(reallive.path))
    assert(Config.write_document(reallive_config.path, {"saves": {"icloud_auto_sync": true}}, true) == OK)
    host.runtime = "reallive"
    var bank := host.runtime_root.path_join("savedata_rs")
    var launches_before_sync := host.launches
    service.prepare_start(reallive, host.launch)
    assert(service.busy and host.launches == launches_before_sync)
    assert(host.player.calls.back() == ["start", bank, "RealLive"])
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    assert(host.launches == launches_before_sync + 1 and service.tracking)
    assert(host.launch_route.runtime == "reallive" and host.launch_route.root == host.runtime_root)
    service.flush()
    assert(host.player.calls.back()[0] == "flush")
    service.stop()
    assert(host.player.calls.back()[0] == "stop")
    host.game_running = false
    service.set_enabled(reallive, false)
    assert(not service.enabled(reallive))
    service.set_enabled(reallive, true)
    assert(host.player.calls.back() == ["enable", bank, "RealLive"])
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    assert(service.enabled(reallive))

    var clannad := {"path": path.path_join("CLANNAD"), "engine": "kirikiri"}
    host.runtime_root = String(clannad.path).path_join("game-files")
    host.runtime = "siglus"
    var chinese_bank := host.runtime_root.path_join("savedata_zh")
    DirAccess.make_dir_recursive_absolute(chinese_bank)
    service.set_enabled(clannad, true)
    assert(host.player.calls.back() == ["enable", chinese_bank, "CLANNAD"])

    host.free()
    check_routed_banks(path)
    check_visualarts_banks(path)
    check_routed_qlie_bank(path)
    preload("res://scripts/game_library_storage.gd")._remove_entry(path)
    print("GAME_SAVE_SYNC_OK: legacy and scoped banks, persistence, launch gate, lifecycle, QLIE and VisualArts routing")
    quit()
