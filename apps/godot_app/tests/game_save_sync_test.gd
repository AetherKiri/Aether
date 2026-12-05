extends SceneTree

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

class Host extends Node:
    const STARTUP_RUNNING := 1
    var game_running := false
    var game_storage_busy := false
    var cached_startup_state := 0
    var tyrano := false
    var launches := 0
    var runtime := "kirikiri"
    var runtime_root := ""
    var player := Player.new()
    func _game_runtime_root(path: String) -> String:
        return path
    func _resolve_launch(game: Dictionary) -> Dictionary:
        return {"runtime": runtime, "root": game.path if runtime_root.is_empty() else runtime_root}
    func _is_tyrano_active() -> bool:
        return tyrano
    func _is_renpy_active() -> bool:
        return false
    func _is_unity_active() -> bool:
        return false
    func launch() -> void:
        launches += 1
        game_running = true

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

func run() -> void:
    var fixture := DirAccess.create_temp("aether-save-sync")
    var path := fixture.get_current_dir()
    var game := {"name": "Display name", "path": path.path_join("游戏一")}
    var other := {"name": "Other", "path": path.path_join("游戏二")}
    DirAccess.make_dir_recursive_absolute(game.path)
    DirAccess.make_dir_recursive_absolute(other.path)
    var host := Host.new()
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
    service.set_enabled(game, false)
    assert(not service.enabled(game))

    # A game imported before RealLive detection can still be listed as Siglus.
    var reallive := {"path": path.path_join("RealLive"), "engine": "siglus"}
    host.runtime_root = String(reallive.path).path_join("game-files")
    DirAccess.make_dir_recursive_absolute(host.runtime_root)
    assert(service._persist(reallive, true) == OK)
    host.runtime = "reallive"
    var bank := host.runtime_root.path_join("savedata_rs")
    service.prepare_start(reallive, host.launch)
    assert(service.busy and host.launches == 1)
    assert(host.player.calls.back() == ["start", bank, "RealLive"])
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    assert(host.launches == 2 and service.tracking)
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
    preload("res://scripts/game_library_storage.gd")._remove_entry(path)
    print("GAME_SAVE_SYNC_OK: defaults, failed download, persistence, launch gate, lifecycle, game isolation, RealLive routing")
    quit()
