extends SceneTree
## Native callbacks may arrive after the user has navigated to another game.
const DAV := preload("res://scripts/game_save_webdav.gd")
const Archive := preload("res://scripts/game_save_archive.gd")

class FakePlayer extends Node:
    var result := ""
    var path := ""
    var action := ""
    var credentials := ""
    var secure_storage := true
    func native_webdav_config_read() -> String:
        return credentials if secure_storage else "error"
    func native_webdav_config_write(json: String) -> bool:
        if not secure_storage:
            return false
        credentials = json
        return true
    func native_save_transfer_begin(value: String, archive: String, _folder: String, _title: String) -> bool:
        action = value
        path = archive
        return true
    func native_save_transfer_take_result() -> String:
        var value := result
        result = ""
        return value

# Replace the network only. Both devices still package and install real ZIPs.
class FakeWebDAV extends RefCounted:
    var remote := ""
    var fault := ""
    func configure(_config: Dictionary) -> bool:
        return true
    func transfer(action: String, key: String, path: String) -> String:
        var zip := remote.path_join(key + ".zip")
        if not fault.is_empty():
            if action == "download":
                DirAccess.copy_absolute(zip, path)
            return fault
        if action == "test":
            return ""
        if action == "upload":
            return "" if DirAccess.copy_absolute(path, zip) == OK else "write_failed"
        return "" if DirAccess.copy_absolute(zip, path) == OK else "webdav_missing"

class Host extends Node:
    var game_running := false
    var game_storage_busy := false
    var player := FakePlayer.new()
    var selected_game := {}
    var detected_engines := {}
    var startup_overrides := {}
    var routes := {}
    func _game_display_title(game: Dictionary) -> String:
        return game.name
    func _game_runtime_root(path: String) -> String:
        return path
    func _game_runtime_kind(path: String) -> String:
        return String(detected_engines.get(path, "kirikiri"))
    func _game_runtime_kind_for_launch(path: String, startup_script: String) -> String:
        if not startup_script.is_empty() and startup_script == startup_overrides.get(path):
            return "qlie"
        return _game_runtime_kind(path)
    func _resolve_launch(game: Dictionary) -> Dictionary:
        if routes.has(game.path):
            return routes[game.path]
        if String(game.get("engine", "")) == "siglus":
            return {"runtime": "reallive", "root": String(game.path).path_join("game-files")}
        return {"runtime": String(game.get("engine", "")), "root": game.path}

class Service extends "res://scripts/game_save_transfer.gd":
    var storage := ""
    var dav := FakeWebDAV.new()
    func _new_webdav_request() -> RefCounted:
        return dav
    var platform := "macOS"
    var file_dialog_opened := false
    var notices: Array[String] = []
    func _storage_path(relative: String) -> String:
        return storage.path_join(relative)
    func _platform_name() -> String:
        return platform
    func _save_to_file() -> void:
        # Route desktop exports without opening a system picker in headless CI.
        file_dialog_opened = true
        phase = "file_dialog"
    func _notice(message: String) -> void:
        notices.append(message)
    func _refresh() -> void:
        pass

var failures := 0
var fixture: DirAccess
var service: Service
var host: Host

func check(value: bool, message: String) -> void:
    if not value:
        failures += 1
        printerr("FAIL: " + message)

func put(path: String, content: String) -> void:
    DirAccess.make_dir_recursive_absolute(path.get_base_dir())
    var file := FileAccess.open(path, FileAccess.WRITE)
    file.store_string(content)
    file.close()

func settle(expected_phase: String) -> bool:
    var deadline := Time.get_ticks_msec() + 5000
    while Time.get_ticks_msec() < deadline:
        if (expected_phase.is_empty() and not service.busy) or (not expected_phase.is_empty() and service.phase == expected_phase):
            return true
        await create_timer(0.01).timeout
    check(false, "Transfer completed before timeout: %s (actual: %s, notices: %s)" % [expected_phase, service.phase, service.notices])
    return false

func finish() -> void:
    host.queue_free()
    await process_frame
    print("Save transfer failures: %d" % failures)
    quit(0 if failures == 0 else 1)

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    fixture = DirAccess.create_temp("aether-transfer-test")
    var path := fixture.get_current_dir()
    host = Host.new()
    host.add_child(host.player)
    root.add_child(host)
    service = Service.new()
    service.storage = path.path_join("storage")
    host.add_child(service)
    var game := {"name": "Game A", "engine": "siglus", "path": path.path_join("A")}
    var other := {"name": "Game B", "engine": "catsystem2", "path": path.path_join("B")}
    var save := String(game.path).path_join("game-files/savedata_rs/save000.sav")
    var old_bank := String(game.path).path_join("savedata/slot.dat")
    var other_save := String(other.path).path_join("savedata/slot.dat")
    put(save, "cloud state")
    put(old_bank, "old bank")
    put(other_save, "other game")
    service.start("share", game)
    host.selected_game = other
    game.name = "Changed after export began"
    if not await settle("native"):
        await finish()
        return
    var zip := ZIPReader.new()
    var opened := zip.open(host.player.path) == OK
    check(opened, "Share receives a real completed ZIP")
    if not opened:
        await finish()
        return
    var manifest = JSON.parse_string(zip.read_file(Archive.MANIFEST).get_string_from_utf8())
    check(manifest is Dictionary and manifest.get("game_name") == "Game A", "Export snapshots the game before asynchronous work")
    check(manifest is Dictionary and manifest.get("engine") == "reallive", "Export uses the detected RealLive engine")
    check(zip.read_file("main/save000.sav").get_string_from_utf8() == "cloud state", "Export reads the RealLive bank")
    zip.close()
    var exported := host.player.path
    host.player.result = '{"status":"presented"}'
    if not await settle(""):
        await finish()
        return
    check(FileAccess.file_exists(exported), "Shared ZIP remains readable by the receiving app")
    put(save, "local state before sync")
    game.name = "Game A"
    service.start("download", game)
    host.selected_game = other
    service.start("download", other)
    check(service.game_name == "Game A", "A second transfer cannot replace an active operation")
    check(DirAccess.copy_absolute(exported, host.player.path) == OK, "Fake cloud supplies the selected archive")
    host.player.result = '{"status":"downloaded"}'
    if not await settle(""):
        await finish()
        return
    check(FileAccess.get_file_as_string(save) == "cloud state", "Downloaded saves restore the original game despite navigation")
    check(FileAccess.get_file_as_string(old_bank) == "old bank", "Restore leaves the game's regular savedata directory intact")
    check(FileAccess.get_file_as_string(other_save) == "other game", "Navigation never redirects restore into another game")
    var backups := DirAccess.open(path.path_join("storage/save_backups").path_join(Archive.folder_name("Game A")))
    check(backups != null and backups.get_files().size() == 1, "Sync retains an automatic local backup")
    check(not FileAccess.file_exists(host.player.path), "Cloud temporary archive is removed after restore")
    service.start("download", other)
    host.player.result = '{"status":"cancelled"}'
    if not await settle(""):
        await finish()
        return
    check(not service.busy and FileAccess.get_file_as_string(other_save) == "other game", "Cancelling the cloud picker does not modify saves")
    host.game_running = true
    var before := host.player.path
    service.start("share", game)
    check(not service.busy and host.player.path == before, "A running game cannot be exported or overwritten")
    host.game_running = false
    # Every runner exercises both platform branches, regardless of its own OS.
    for platform: String in ["macOS", "iOS", "Android", "Linux", "Windows"]:
        service.platform = platform
        service.file_dialog_opened = false
        host.player.path = ""
        host.player.action = ""
        service.start("share", game)
        var native_share := platform in ["macOS", "iOS", "Android"]
        if not await settle("native" if native_share else "file_dialog"):
            await finish()
            return
        if native_share:
            check(host.player.action == "share" and FileAccess.file_exists(host.player.path), platform + " shares the completed ZIP through the native bridge")
            check(not service.file_dialog_opened, platform + " does not open the desktop save picker")
            host.player.result = '{"status":"cancelled"}'
            if not await settle(""):
                await finish()
                return
        else:
            check(service.file_dialog_opened and FileAccess.file_exists(service.archive_path), platform + " offers the completed ZIP through a save picker")
            check(host.player.action.is_empty(), platform + " does not call the unsupported native share bridge")
            service._finish("")
    service.platform = "iOS"
    for runtime: String in ["silky", "nekosdk", "csystem", "malie", "eagls", "ats", "tmrhiro"]:
        var folder := path.path_join(runtime)
        var nested := folder.path_join("game-files")
        var entry := {"name": runtime, "path": folder, "engine": "kirikiri"}
        host.routes[folder] = {"runtime": runtime, "root": nested}
        var slot := nested.path_join("savedata/slot.dat")
        var outer := folder.path_join("savedata/slot.dat")
        put(slot, runtime + " progress")
        put(outer, "unrelated")
        service.start("share", entry)
        if not await settle("native"):
            await finish()
            return
        var shared := host.player.path
        check(service.game_engine == runtime, runtime + " exports with the active engine")
        host.player.result = '{"status":"presented"}'
        await settle("")
        put(slot, "new local state")
        entry.engine = runtime
        service.start("download", entry)
        check(DirAccess.copy_absolute(shared, host.player.path) == OK, runtime + " copy shared archive")
        host.player.result = '{"status":"downloaded"}'
        await settle("")
        check(FileAccess.get_file_as_string(slot) == runtime + " progress", runtime + " restores the active slot")
        check(FileAccess.get_file_as_string(outer) == "unrelated", runtime + " leaves the outer bank alone")

    var qlie_root := path.path_join("QLIE")
    var qlie := {"name": "QLIE", "engine": "kirikiri", "path": qlie_root}
    host.detected_engines[qlie_root] = "qlie"
    put(qlie_root.path_join("SaveData/story.svd"), "native save")
    service.start("share", qlie)
    if await settle("native"):
        var qlie_zip := ZIPReader.new()
        var qlie_opened := qlie_zip.open(host.player.path) == OK
        check(qlie_opened, "Legacy QLIE library entries reach the share bridge")
        if qlie_opened:
            check(qlie_zip.read_file("main/story.svd").get_string_from_utf8() == "native save", "Share uses the QLIE save directory identified by the runtime probe")
            var qlie_manifest = JSON.parse_string(qlie_zip.read_file(Archive.MANIFEST).get_string_from_utf8())
            check(qlie_manifest is Dictionary and qlie_manifest.get("engine") == "qlie", "Legacy library entries produce portable archives with the QLIE engine")
            qlie_zip.close()
        host.player.result = '{"status":"presented"}'
        await settle("")
    host.detected_engines.erase(qlie_root)
    qlie["startupScript"] = "Script/alternate.s"
    host.startup_overrides[qlie_root] = qlie.startupScript
    service.start("share", qlie)
    if await settle("native"):
        var override_zip := ZIPReader.new()
        var override_opened := override_zip.open(host.player.path) == OK
        check(override_opened, "QLIE games with an alternate startup reach the save transfer bridge")
        if override_opened:
            check(override_zip.read_file("main/story.svd").get_string_from_utf8() == "native save", "Save transfer uses the same bank as a QLIE launch with an alternate startup")
            var override_manifest = JSON.parse_string(override_zip.read_file(Archive.MANIFEST).get_string_from_utf8())
            check(override_manifest is Dictionary and override_manifest.get("engine") == "qlie", "The alternate-startup QLIE archive uses the QLIE engine label")
            override_zip.close()
        host.player.result = '{"status":"presented"}'
        await settle("")
    await check_webdav(path)
    await finish()

func check_webdav(path: String) -> void:
    var config := {"server": "https://dav.example.org/files/", "directory": "Aether/存档",
        "username": "fixture-user", "password": "fixture-password"}
    var archive_a := {"path": path.path_join("One/data.xp3")}
    var archive_b := {"path": path.path_join("Two/data.xp3")}
    put(archive_a.path, "one")
    put(archive_b.path, "two")
    check(DAV.game_name(archive_a) == "One/data.xp3" and DAV.game_name(archive_a) != DAV.game_name(archive_b), "Standalone files with common names use their game folders")
    service.platform = "macOS"
    service.dav.remote = path.path_join("remote")
    DirAccess.make_dir_recursive_absolute(service.dav.remote)
    for bad in [{"server": "http://dav.example.org"}, {"server": "https://name:password@host/"},
            {"directory": "saves/../other"}, {"directory": "/other"}, {"password": ""}]:
        check(not service.save_webdav_config(config.merged(bad, true)), "Invalid WebDAV settings are rejected")
    host.player.secure_storage = false
    check(not service.save_webdav_config(config) and host.player.credentials.is_empty(), "Secure storage has no plaintext fallback")
    host.player.secure_storage = true
    service.test_webdav(config)
    await settle("")
    check(host.player.credentials.is_empty() and "passed" in service.notices.back(), "Test connection does not save credentials")
    check(service.save_webdav_config(config), "Save WebDAV settings through system storage")
    var first := {"name": "My title", "engine": "siglus", "path": path.path_join("Apple/物語")}
    var second := {"name": "Another title", "engine": "siglus", "path": path.path_join("Android/物語")}
    var slot := "game-files/savedata_rs/slot.sav"
    put(first.path.path_join(slot), "chapter 4")
    put(second.path.path_join(slot), "chapter 1")
    service.start("webdav_upload", first)
    host.selected_game = second
    check(not service.save_webdav_config({}), "Active WebDAV settings cannot be cleared mid-transfer")
    await settle("")
    var remote := service.dav.remote.path_join(DAV.key("物語", "reallive") + ".zip")
    var digest := FileAccess.get_sha256(remote)
    check(not digest.is_empty() and not FileAccess.file_exists(service.archive_path), "Verified backup uses resolved runtime and library folder")
    check("Last backup" in service.webdav_status(first), "Successful backup records its creation time")
    var history := FileAccess.get_file_as_string(service.storage.path_join("webdav_history.json"))
    for field in config.values():
        check(not history.contains(field), "Transfer history contains no WebDAV configuration")
    service.dav.fault = "webdav_auth"
    service.start("webdav_upload", first)
    await settle("")
    var status := service.webdav_status(first)
    check("denied" in status and "Last backup" in status and FileAccess.get_sha256(remote) == digest, "Authentication failure keeps the previous backup and timestamp")

    service.platform = "Android"
    service.storage = path.path_join("second-device")
    service.dav.fault = "webdav_network"
    service.start("webdav_download", second)
    await settle("")
    var save := String(second.path).path_join(slot)
    check(FileAccess.get_file_as_string(save) == "chapter 1" and not FileAccess.file_exists(service.archive_path), "Network errors discard staged downloads before import")
    service.dav.fault = ""
    service.start("webdav_download", second)
    host.selected_game = first
    second.name = "Changed again"
    await settle("")
    check(FileAccess.get_file_as_string(save) == "chapter 4", "Another platform restores despite display-name changes and navigation")
    check("Last backup" in service.webdav_status(second), "Another device learns the backup time from the manifest")
    var folder := service.storage.path_join("save_backups").path_join(Archive.folder_name("物語"))
    var files := DirAccess.get_files_at(folder)
    var zip := ZIPReader.new()
    check(files.size() == 1 and zip.open(folder.path_join(files[0])) == OK and zip.read_file("main/slot.sav").get_string_from_utf8() == "chapter 1", "Restore backs up local progress before replacing it")
    zip.close()

    var other := {"name": second.name, "engine": "siglus", "path": path.path_join("Android/Other")}
    var wrong := service.dav.remote.path_join(DAV.key("Other", "reallive") + ".zip")
    DirAccess.copy_absolute(remote, wrong)
    put(other.path.path_join(slot), "unrelated")
    service.start("webdav_download", other)
    await settle("")
    check("does not match" in service.notices.back() and FileAccess.get_file_as_string(other.path.path_join(slot)) == "unrelated", "Mislabeled backup of a different game is rejected")
    put(remote, "corrupt zip")
    service.start("webdav_download", second)
    await settle("")
    check(FileAccess.get_file_as_string(save) == "chapter 4" and DirAccess.get_files_at(folder).size() == 1, "Invalid ZIP never replaces or backs up local files")
    check(service.save_webdav_config({}) and service.webdav_status(second).is_empty() and host.player.credentials.is_empty(), "Clearing settings forgets credentials and local history")
