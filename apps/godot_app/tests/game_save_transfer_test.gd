extends SceneTree
## Native callbacks may arrive after the user has navigated to another game.
const Archive := preload("res://scripts/game_save_archive.gd")

class FakePlayer extends Node:
    var result := ""
    var path := ""
    var action := ""
    var accepts := true
    func native_save_transfer_begin(value: String, archive: String, _folder: String, _title: String) -> bool:
        action = value
        path = archive
        return accepts
    func native_save_transfer_take_result() -> String:
        var value := result
        result = ""
        return value

class FakeJsonPicker extends Node:
    var payload := ""
    var filename := ""
    var status := "saved"
    func save_json(data: String, name: String) -> String:
        payload = data
        filename = name
        await get_tree().process_frame
        return status

class Host extends Node:
    var game_running := false
    var player := FakePlayer.new()
    var selected_game := {}
    var json_picker := FakeJsonPicker.new()
    var file_dialog: FileDialog
    var launch_route: Dictionary
    var detected_engines := {}
    var startup_overrides := {}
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
        if not launch_route.is_empty():
            return launch_route
        var path := String(game.path)
        var runtime := String(game.get("engine", ""))
        var startup := String(game.get("startupScript", ""))
        if runtime == "qlie" or _game_runtime_kind_for_launch(path, startup) == "qlie":
            return {"host": "legacy", "runtime": "qlie", "root": path,
                "engine_option": "qlie", "entry": path, "startup_script": startup}
        if runtime == "siglus":
            return {"runtime": "reallive", "root": path.path_join("game-files")}
        return {"runtime": runtime, "root": path}
    func _media_records_backup() -> FakeJsonPicker:
        return json_picker
    func _create_file_dialog(title: String, mode: int, filters: PackedStringArray) -> FileDialog:
        file_dialog = FileDialog.new()
        file_dialog.title = title
        file_dialog.file_mode = mode
        file_dialog.filters = filters
        return file_dialog

class Service extends "res://scripts/game_save_transfer.gd":
    var storage := ""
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

func check_automatic_save_entry(root: String) -> void:
    var game := {"path": root, "engine": "kirikiri", "launchFile": ""}
    host.launch_route = {"host": "legacy", "engine_option": "auto", "entry": root}
    check(service._automatic_save_entry("kirikiri", game) == root,
        "Save routing uses the actual directory even when the legacy host is chosen")
    host.launch_route.host = "native"
    check(service._automatic_save_entry("kirikiri", game) == root,
        "Save routing uses the same directory for native automatic playback")
    for override in [{"launchFile": "data.xp3"}, {"archiveFileEntry": true}, {"startupScript": "custom.tjs"}]:
        check(service._automatic_save_entry("kirikiri", game.merged(override, true)).is_empty(),
            "Explicit launch choices keep their original save routing")
    check(service._automatic_save_entry("artemis", game).is_empty(), "Known Artemis cards keep their existing route")
    host.launch_route.startup_script = root.path_join("custom.tjs")
    check(service._automatic_save_entry("kirikiri", game).is_empty(), "A routed custom startup keeps its original save routing")
    host.launch_route.erase("startup_script")
    host.launch_route.engine_option = "kirikiri"
    check(service._automatic_save_entry("kirikiri", game).is_empty(), "An explicit engine option prevents automatic save routing")
    host.launch_route.engine_option = "auto"
    host.launch_route.host = "unavailable"
    check(service._automatic_save_entry("kirikiri", game).is_empty(), "An unavailable launch route leaves saves alone")
    host.launch_route = {}

func _initialize() -> void:
    call_deferred("run")

func run() -> void:
    fixture = DirAccess.create_temp("aether-transfer-test")
    var path := fixture.get_current_dir()
    host = Host.new()
    host.add_child(host.player)
    host.add_child(host.json_picker)
    root.add_child(host)
    service = Service.new()
    service.storage = path.path_join("storage")
    host.add_child(service)
    check_automatic_save_entry(path)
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
    await check_qlie_exports(path)
    await check_legacy_text_exports(path)
    await check_library_exports(path)
    await finish()

func check_qlie_exports(path: String) -> void:
    service.platform = "iOS"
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

func check_legacy_text_exports(path: String) -> void:
    var game := {"name": "Private Name", "engine": "rfvp", "path": path.path_join("private"), "rfvpEncoding": "CP936"}
    var config := String(game.path).path_join("aether_config.json")
    put(config, '{"text":{"font_file":""}}')
    var expected: Dictionary = JSON.parse_string('{"format":"aether.game-text","version":1,"runtime":"rfvp","text":{"legacy_encoding":"GBK"}}')
    service.platform = "iOS"
    service.export_legacy_text(game, "rfvp")
    var shared := host.player.path
    check(service.busy and service.phase == "text_share" and host.player.action == "share", "iOS uses the shared native transfer owner")
    check(JSON.parse_string(FileAccess.get_file_as_string(shared)) == expected, "The staged iOS JSON omits the title and local path")
    service.start("download", {"engine": "rfvp"})
    check(service.phase == "text_share" and host.player.path == shared, "A save operation cannot consume the JSON share result")
    host.player.result = '{"status":"shared"}'
    if not await settle(""):
        return
    check(FileAccess.file_exists(shared), "A successful iOS share keeps the document readable by the recipient")
    service.export_legacy_text(game, "rfvp")
    var cancelled := host.player.path
    host.player.result = '{"status":"cancelled"}'
    if not await settle(""):
        return
    check(not FileAccess.file_exists(cancelled), "Cancelling an iOS share deletes its staging copy")
    host.player.accepts = false
    service.export_legacy_text(game, "rfvp")
    check(not service.busy and not FileAccess.file_exists(host.player.path), "A rejected native request cleans up its staging copy")

    service.platform = "Android"
    service.export_legacy_text(game, "rfvp")
    if not await settle(""):
        return
    check(host.json_picker.filename == service.TEXT_EXPORT_NAME and JSON.parse_string(host.json_picker.payload) == expected,
        "Android sends the interoperable JSON to the existing document picker")
    host.json_picker.status = "cancelled"
    var displayed := service.notices.size()
    service.export_legacy_text(game, "rfvp")
    if not await settle(""):
        return
    check(service.notices.size() == displayed, "Cancelling Android export shows no success notice")

    service.platform = "macOS"
    service.export_legacy_text(game, "rfvp")
    var selected := path.path_join("exported.json")
    check(host.file_dialog != null and host.file_dialog.file_mode == FileDialog.FILE_MODE_SAVE_FILE, "macOS offers a JSON save dialog")
    host.file_dialog.file_selected.emit(selected)
    host.file_dialog.queue_free()
    await process_frame
    check(JSON.parse_string(FileAccess.get_file_as_string(selected)) == expected, "Desktop writes the selected export")
    service.export_legacy_text(game, "rfvp")
    host.file_dialog.file_selected.emit(config)
    host.file_dialog.queue_free()
    await process_frame
    check(FileAccess.get_file_as_string(config) == '{"text":{"font_file":""}}', "The export cannot replace the game configuration")
    put(config, '{"text":{"encoding":""}}')
    service.export_legacy_text(game, "rfvp")
    check(not service.busy, "An explicitly empty choice suppresses a stale library export")

func check_library_exports(path: String) -> void:
    var original := path.path_join("aetherkiri_games.json")
    var games := [
        {"path": path, "title": "本編 🎮", "launchFile": "", "lastPlayed": 1710111111, "playDurationSeconds": 172},
        {"path": path.path_join("直接起動 🎮.HCB"), "title": "Moved direct file", "archiveFileEntry": true, "launchFile": "Ignore.hcb"},
    ]
    put(original, JSON.stringify(games))
    var saved_original := FileAccess.get_file_as_string(original)
    var expected: Dictionary = JSON.parse_string(JSON.stringify(service.GameLibraryCards.document(games)))
    var busy_states: Array[bool] = []
    service.busy_changed.connect(func(active: bool): busy_states.append(active))

    service.platform = "iOS"
    host.player.accepts = true
    service.export_library_cards(games)
    var shared := host.player.path
    check(service.busy and service.phase == "library_share" and host.player.action == "share", "iOS shares the completed library JSON through the existing bridge")
    check(JSON.parse_string(FileAccess.get_file_as_string(shared)) == expected, "The iOS share contains the exact library envelope")
    service.export_library_cards(games)
    check(host.player.path == shared, "A second request does not replace the pending share")
    host.player.result = '{"status":"shared"}'
    if not await settle(""):
        return
    check(FileAccess.file_exists(shared), "The recipient can still read a successful iOS share")
    check(busy_states == [true, false], "The export action is disabled only while the share is active")

    service.export_library_cards(games)
    var cancelled := host.player.path
    host.player.result = '{"status":"cancelled"}'
    if not await settle(""):
        return
    check(not FileAccess.file_exists(cancelled), "Cancelling an iOS export cleans up the temporary copy")

    service.platform = "Android"
    host.json_picker.status = "saved"
    service.export_library_cards(games)
    if not await settle(""):
        return
    check(host.json_picker.filename == service.GameLibraryCards.FILE_NAME and not host.json_picker.payload.contains("🎮"),
        "Android sends JNI-safe JSON to its document picker")
    check(JSON.parse_string(host.json_picker.payload) == expected, "Android Unicode and history round-trip through JNI escaping")
    var android_cards: Array = JSON.parse_string(host.json_picker.payload).games
    check(android_cards[1].get("directFile") == "直接起動 🎮.HCB" and not android_cards[1].has("launchFile"),
        "The direct basename also survives native document transport")

    service.platform = "macOS"
    service.export_library_cards(games)
    var export := path.path_join("saved-library.json")
    check(host.file_dialog.current_file == service.GameLibraryCards.FILE_NAME, "The desktop dialog proposes a library JSON filename")
    host.file_dialog.file_selected.emit(export)
    host.file_dialog.queue_free()
    await process_frame
    check(JSON.parse_string(FileAccess.get_file_as_string(export)) == expected, "Desktop writes only the selected output")

    service.export_library_cards(games)
    host.file_dialog.file_selected.emit(original)
    host.file_dialog.queue_free()
    await process_frame
    check(FileAccess.get_file_as_string(original) == saved_original, "The user catalog cannot be overwritten by the export")

    var picker := host.file_dialog
    var oversized := []
    oversized.resize(1025)
    oversized.fill({"title": "X".repeat(service.GameLibraryCards.MAXIMUM_TITLE_BYTES)})
    service.export_library_cards(oversized)
    check(not service.busy and host.file_dialog == picker and service.notices[-1].contains("1 MiB"), "Oversized exports report the limit before opening a picker")
