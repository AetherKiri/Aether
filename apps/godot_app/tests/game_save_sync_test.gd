extends SceneTree

const Locations := preload("res://scripts/game_save_locations.gd")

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
    var godot_guest := false
    var launches := 0
    var detected_engines := {}
    var startup_overrides := {}
    var player := Player.new()
    func _game_runtime_root(path: String) -> String:
        return path
    func _game_runtime_kind(path: String) -> String:
        return String(detected_engines.get(path, "kirikiri"))
    func _game_runtime_kind_for_launch(path: String, startup_script: String) -> String:
        if not startup_script.is_empty() and startup_script == startup_overrides.get(path):
            return "qlie"
        return _game_runtime_kind(path)
    var runtime := "kirikiri"
    var runtime_root := ""
    func _resolve_launch(game: Dictionary) -> Dictionary:
        return {"runtime": runtime, "root": game.path if runtime_root.is_empty() else runtime_root}
    func _is_tyrano_active() -> bool:
        return tyrano
    func _is_renpy_active() -> bool:
        return false
    func _is_unity_active() -> bool:
        return false
    func _is_godot_guest_active() -> bool:
        return godot_guest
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

    # Keep the cloud identity of the imported folder even when the executable
    # resolves to a nested runtime and the library still has the old label.
    host.game_running = false
    for runtime: String in ["silky", "nekosdk", "csystem", "malie", "eagls", "ats", "tmrhiro"]:
        var folder := "游戏-" + runtime
        var entry := {"path": path.path_join(folder), "engine": "kirikiri"}
        host.detected_engines[entry.path] = runtime
        assert(Locations.save_engine(host, entry) == runtime)
        assert(Locations.launch_location(entry.path, "kirikiri", {"runtime": runtime, "root": ""}) == {
            "root": entry.path, "engine": runtime,
        })
        host.detected_engines.erase(entry.path)
        host.runtime = runtime
        host.runtime_root = String(entry.path).path_join("game-files")
        DirAccess.make_dir_recursive_absolute(host.runtime_root)
        var native_bank := host.runtime_root.path_join("savedata")
        service.set_enabled(entry, true)
        assert(host.player.calls.back() == ["enable", native_bank, folder], runtime)
        host.player.result = JSON.stringify({"status": "ready"})
        service._process(0)
        assert(service.enabled(entry))
        entry.engine = runtime
        service.prepare_start(entry, host.launch)
        assert(service.busy and not host.game_running)
        assert(host.player.calls.back() == ["start", native_bank, folder], runtime)
        host.player.result = JSON.stringify({"status": "ready"})
        service._process(0)
        assert(service.tracking and host.game_running)
        service.stop()
        host.game_running = false
        service.set_enabled(entry, false)
        assert(not service.enabled(entry))

    # A game imported before RealLive detection can still be listed as Siglus.
    var reallive := {"path": path.path_join("RealLive"), "engine": "siglus"}
    host.runtime_root = String(reallive.path).path_join("game-files")
    DirAccess.make_dir_recursive_absolute(host.runtime_root)
    assert(service._persist(reallive, true) == OK)
    host.runtime = "reallive"
    var bank := host.runtime_root.path_join("savedata_rs")
    var launches_before_sync := host.launches
    service.prepare_start(reallive, host.launch)
    assert(service.busy and host.launches == launches_before_sync)
    assert(host.player.calls.back() == ["start", bank, "RealLive"])
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)
    assert(host.launches == launches_before_sync + 1 and service.tracking)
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
    host.player.result = JSON.stringify({"status": "ready"})
    service._process(0)

    var luca := {"path": path.path_join("Story"), "engine": "n2system"}
    host.runtime_root = String(luca.path).path_join("game-files")
    host.runtime = "luca"
    DirAccess.make_dir_recursive_absolute(host.runtime_root)
    service.set_enabled(luca, true)
    assert(host.player.calls.back() == ["enable", host.runtime_root.path_join("savedata/luca"), "Story"])

    host.free()
    preload("res://scripts/game_library_storage.gd")._remove_entry(path)
    print("GAME_SAVE_SYNC_OK: defaults, failed download, persistence, launch gate, lifecycle, game isolation, nested runtime roots, QLIE and VisualArts routing")
    quit()
