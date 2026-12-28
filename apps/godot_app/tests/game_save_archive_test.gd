extends SceneTree

const Archive := preload("res://scripts/game_save_archive.gd")
const Locations := preload("res://scripts/game_save_locations.gd")
var failures := 0
var fixture: DirAccess

func check(value: bool, message: String) -> void:
    if not value:
        failures += 1
        printerr("FAIL: " + message)

func put(path: String, bytes: PackedByteArray) -> void:
    DirAccess.make_dir_recursive_absolute(path.get_base_dir())
    var file := FileAccess.open(path, FileAccess.WRITE)
    file.store_buffer(bytes)
    file.close()

func forged(path: String, name: String, entry: String, bytes: PackedByteArray, digest: String = "") -> void:
    var hash := HashingContext.new()
    hash.start(HashingContext.HASH_SHA256)
    hash.update(bytes)
    var manifest := {"format": "aether-saves", "version": 1, "game_name": name, "engine": "catsystem2",
        "files": [{"path": entry, "size": bytes.size(), "sha256": hash.finish().hex_encode() if digest.is_empty() else digest}]}
    var zip := ZIPPacker.new()
    zip.open(path)
    zip.start_file(Archive.MANIFEST)
    zip.write_file(JSON.stringify(manifest).to_utf8_buffer())
    zip.close_file()
    zip.start_file(entry)
    zip.write_file(bytes)
    zip.close_file()
    zip.close()

func _check_luca(base: String) -> void:
    var game := base.path_join("Story")
    var user := base.path_join("profile")
    var route := Locations.launch_location(base, "n2system", {"runtime": "luca", "root": game})
    check(route.root == game and route.engine == "luca", "Use the LUCA launch root for older library entries")
    var bank := game.path_join("savedata/luca")
    var original := PackedByteArray([1, 2])
    var current := PackedByteArray([3, 4])
    var files := ["data001.dat", "data001.info", "data001.thm"]
    for file in files:
        put(game.path_join("savedata").path_join(file), original)
    put(user.path_join("luca/other/slot"), original)
    var banks := Locations.resolve(route.root, route.engine, {}, user)
    check(banks.main.path == bank, "LUCA export never falls back to the shared application directory")
    check(Locations.prepare_import(game, "luca", {}, user) == "launch_required", "Let LUCA identify any old saves before importing")
    put(bank.path_join("123/slot"), current)
    put(bank.path_join("456/slot"), current)
    check(Locations.prepare_import(game, "luca", {}, user) == "", "Import into an existing LUCA bank")
    check(Locations.resolve(game, "luca", {}, user, true) == banks, "LUCA reads and writes use the same game-local directory")
    var archive := base.path_join("luca.zip")
    var backup := base.path_join("luca-backup.zip")
    check(Archive.export_zip("Story", "luca", banks, archive).get("count") == 2, "Only this game's LUCA slots are exported")
    put(bank.path_join("123/slot"), original)
    check(Archive.import_zip("Story", "luca", banks, archive, backup).ok, "Restore a LUCA archive")
    check(FileAccess.get_file_as_bytes(bank.path_join("123/slot")) == current, "Restore nested LUCA saves")
    check(FileAccess.get_file_as_bytes(user.path_join("luca/other/slot")) == original, "Preserve other games in the old application bank")
    for file in files:
        check(FileAccess.get_file_as_bytes(game.path_join("savedata").path_join(file)) == original, "Preserve original PC save data")
    if OS.get_name() in ["Linux", "macOS"]:
        var other := base.path_join("Other")
        DirAccess.make_dir_recursive_absolute(other)
        check(fixture.create_link(game.path_join("savedata"), other.path_join("savedata")) == OK, "Create a link to another game's saves")
        check(not Locations.prepare_import(other, "luca", {}, user).is_empty(), "LUCA import rejects a linked parent")
        check(not Archive.export_zip("Other", "luca", Locations.resolve(other, "luca", {}, user), base.path_join("other.zip")).ok,
            "LUCA export rejects a linked parent")

func _initialize() -> void:
    fixture = DirAccess.create_temp("aether-save-test")
    var root := fixture.get_current_dir()
    _check_luca(root.path_join("luca-test"))
    var game := root.path_join("game/savedata")
    var other := root.path_join("other/savedata")
    var banks := {"main": {"path": game, "exclude": ["cache"]}}
    var bytes := PackedByteArray([0, 1, 128, 255, 6])
    var first := game.path_join("slot.aecs2")
    var second := game.path_join("中文/缩略图.bin")
    put(first, bytes)
    put(second, "预览".to_utf8_buffer())
    put(game.path_join("cache/secret"), "cache".to_utf8_buffer())
    put(other.path_join("slot.aecs2"), "other game".to_utf8_buffer())
    var archive := root.path_join("saves.zip")
    var backup := root.path_join("backup.zip")
    var exported := Archive.export_zip(" 游戏甲 ", "catsystem2", banks, archive)
    check(exported.ok and exported.get("count") == 2, "Only current game's saves, including thumbnails, are archived")
    check(Archive._bounded_zip(archive), "Export passes bounded ZIP validation")
    var zip := ZIPReader.new()
    check(zip.open(archive) == OK, "Export is a standard ZIP")
    check(zip.read_file("main/slot.aecs2") == bytes, "Binary save content survives ZIP")
    check(zip.file_exists("main/中文/缩略图.bin") and not zip.file_exists("main/cache/secret"), "Unicode paths work and caches are excluded")
    var metadata = JSON.parse_string(zip.read_file(Archive.MANIFEST).get_string_from_utf8())
    check(metadata.game_name == "游戏甲" and not JSON.stringify(metadata).contains(root), "Portable manifest carries a game name, never local paths")
    zip.close()
    put(first, "new local save".to_utf8_buffer())
    var rejected := Archive.import_zip("游戏乙", "catsystem2", banks, archive, backup)
    check(not rejected.ok and rejected.error == "different_game", "A different game name is rejected")
    check(FileAccess.get_file_as_bytes(first) == "new local save".to_utf8_buffer() and not FileAccess.file_exists(backup), "Rejected import never writes or backs up unrelated saves")
    check(not Archive.import_zip("游戏甲", "bgi", banks, archive, backup).ok, "A different engine is rejected")
    # Simulate a case-sensitive local bank on every test platform. A valid
    # download must not replace a slot if the backup cannot be imported.
    var ambiguous := banks.duplicate()
    ambiguous["MAIN"] = banks.main
    var unsafe_backup := root.path_join("ambiguous.zip")
    check(not Archive.import_zip("游戏甲", "catsystem2", ambiguous, archive, unsafe_backup).ok and
        FileAccess.get_file_as_bytes(first) == "new local save".to_utf8_buffer(), "Local backup must itself pass portable validation before overwrite")
    var restored := Archive.import_zip("游戏甲", "catsystem2", banks, archive, backup)
    check(restored.ok and FileAccess.get_file_as_bytes(first) == bytes, "Matching archive restores the selected game")
    check(zip.open(backup) == OK and zip.read_file("main/slot.aecs2") == "new local save".to_utf8_buffer(), "Previous local saves are retained in a ZIP backup")
    zip.close()
    check(FileAccess.get_file_as_bytes(other.path_join("slot.aecs2")) == "other game".to_utf8_buffer(), "Other games remain untouched")
    for path in ["main/../escape", "/absolute", "main/C:/escape", "main/dir\\escape", "unknown/file"]:
        var bad := root.path_join("bad.zip")
        forged(bad, "游戏甲", path, bytes)
        check(not Archive.import_zip("游戏甲", "catsystem2", banks, bad, backup).ok, "Reject traversal or unrecognized bank: " + path)
    var bad := root.path_join("bad.zip")
    forged(bad, "游戏甲", "main/slot.aecs2", bytes, "incorrect")
    check(not Archive.import_zip("游戏甲", "catsystem2", banks, bad, backup).ok and FileAccess.get_file_as_bytes(first) == bytes, "Checksum failures are detected before writing")
    # A write failure after one file was replaced must roll that file back.
    put(first, "before rollback".to_utf8_buffer())
    put(second + ".aether-restore-old", "occupied".to_utf8_buffer())
    check(not Archive.import_zip("游戏甲", "catsystem2", banks, archive, root.path_join("rollback.zip")).ok, "Conflicting transaction file rejects restore")
    check(FileAccess.get_file_as_bytes(first) == "before rollback".to_utf8_buffer(), "A partial write is rolled back")
    DirAccess.remove_absolute(second + ".aether-restore-old")
    if OS.get_name() != "Windows":
        fixture.create_link(other, game.path_join("linked"))
        check(not Archive.export_zip("游戏甲", "catsystem2", banks, root.path_join("linked.zip")).ok, "Exports do not follow links into another game")
        forged(bad, "游戏甲", "main/linked/slot.aecs2", bytes)
        check(not Archive.import_zip("游戏甲", "catsystem2", banks, bad, backup).ok, "Imports do not follow links into another game")
        DirAccess.remove_absolute(game.path_join("linked"))
    var empty := {"main": {"path": root.path_join("empty")}}
    check(Archive.export_zip("Game", "catsystem2", empty, root.path_join("empty.zip")).get("error") == "no_saves", "No empty archive is offered for sharing")
    check(Archive.folder_name("游戏甲") != Archive.folder_name("游戏乙"), "Cloud folders separate games by name")
    check(Archive.folder_name("a/b") != Archive.folder_name("a:b"), "Filename sanitization cannot collide between names")
    check(Archive.safe_relative(Archive.folder_name("../坏名字")), "Cloud folder names cannot escape the selected folder")
    var user := root.path_join("user")
    var resolved := Locations.resolve(root.path_join("game"), "catsystem2", {}, user)
    check(resolved.main.path == game, "Game-local saves use the current game directory")
    var qlie_root := root.path_join("qlie")
    put(qlie_root.path_join("SaveData/story.svd"), bytes)
    put(qlie_root.path_join("SaveData/story.svd.bmp"), bytes)
    if not DirAccess.dir_exists_absolute(qlie_root.path_join("savedata")):
        put(qlie_root.path_join("savedata/unrelated.dat"), bytes)
    put(qlie_root.path_join("GameData/assets.pack"), bytes)
    resolved = Locations.resolve(qlie_root, "qlie", {}, user)
    check(resolved.main.path == qlie_root.path_join("SaveData"), "QLIE selects its native game-local bank")
    var qlie_archive := root.path_join("qlie.zip")
    check(Archive.export_zip("QLIE", "qlie", resolved, qlie_archive).get("count") == 2, "QLIE exports only saves and thumbnails from SaveData")
    check(zip.open(qlie_archive) == OK and zip.read_file("main/story.svd") == bytes and zip.file_exists("main/story.svd.bmp"), "QLIE uses portable archive paths")
    zip.close()
    var fresh := Locations.resolve(root.path_join("fresh"), "qlie", {}, user)
    check(Archive.export_zip("QLIE", "qlie", fresh, root.path_join("fresh.zip")).get("error") == "no_saves", "QLIE without a local save bank reports no saves")
    check(Archive.import_zip("QLIE", "qlie", fresh, qlie_archive, root.path_join("fresh-backup.zip")).ok and FileAccess.get_file_as_bytes(root.path_join("fresh/SaveData/story.svd")) == bytes, "QLIE restores straight into SaveData before the first local save")
    var blocked_root := root.path_join("read-only-game")
    put(blocked_root.path_join("SaveData"), bytes) # Prevent directory creation on all OSes.
    check(Locations.qlie_save_dir(blocked_root, user).is_empty(), "QLIE requires a writable game-local SaveData directory")
    var bank := Locations.qlie_legacy_directory(blocked_root, user)
    check(not DirAccess.dir_exists_absolute(bank), "Blocked launch does not create an application save bank")
    # Simulate a slot made by the previous fallback implementation while the
    # game folder was read-only, then restore access to the game-local bank.
    put(bank.path_join("story.svd"), bytes)
    put(bank.path_join("story.svd.bmp"), "preview".to_utf8_buffer())
    var legacy_export := root.path_join("qlie-legacy.zip")
    check(not Locations.prepare_import(blocked_root, "qlie", {}, user).is_empty(), "Import requires writable game-local storage")
    check(DirAccess.remove_absolute(blocked_root.path_join("SaveData")) == OK, "Restore game-local storage")
    check(Locations.resolve(blocked_root, "qlie", {}, user).main.path == bank, "Export discovers old fallback saves before migration")
    check(Archive.export_zip("QLIE", "qlie", Locations.resolve(blocked_root, "qlie", {}, user), legacy_export).get("count") == 2, "Old fallback slots can be exported before launch")
    check(Locations.qlie_save_dir(blocked_root, user) == blocked_root.path_join("SaveData"), "Restored game folder becomes the runtime save location")
    check(FileAccess.get_file_as_bytes(blocked_root.path_join("SaveData/story.svd")) == bytes, "Migrated slot remains loadable byte-for-byte")
    check(FileAccess.get_file_as_bytes(bank.path_join("story.svd")) == bytes, "Migration retains original fallback saves")
    resolved = Locations.resolve(blocked_root, "qlie", {}, user)
    check(Archive.export_zip("QLIE", "qlie", resolved, legacy_export).get("count") == 2, "Migrated slots and thumbnails remain exportable")
    check(zip.open(legacy_export) == OK and zip.read_file("main/story.svd") == bytes, "Migrated slot export preserves save contents")
    zip.close()
    var moved_root := root.path_join("moved-game")
    check(DirAccess.rename_absolute(blocked_root, moved_root) == OK, "Move the complete game folder")
    check(Locations.qlie_save_dir(moved_root, user) == moved_root.path_join("SaveData") and FileAccess.get_file_as_bytes(moved_root.path_join("SaveData/story.svd")) == bytes, "Moving the game folder retains its migrated slot")
    put(moved_root.path_join("SaveData/story.svd"), "new progress".to_utf8_buffer())
    check(Locations.qlie_save_dir(moved_root, user) == moved_root.path_join("SaveData") and FileAccess.get_file_as_bytes(moved_root.path_join("SaveData/story.svd")) == "new progress".to_utf8_buffer(), "Reopening preserves newer local progress")
    var stale_root := root.path_join("stale-local-game")
    var stale_legacy := Locations.qlie_legacy_directory(stale_root, user)
    put(stale_root.path_join("SaveData/story.svd"), "old local slot".to_utf8_buffer())
    put(stale_root.path_join("SaveData/old-sidecar.bmp"), bytes)
    put(stale_legacy.path_join("story.svd"), "fallback progress".to_utf8_buffer())
    put(stale_legacy.get_base_dir().path_join(".aether-save-bank"), "Aether save migration 1\n".to_utf8_buffer())
    check(Locations.resolve(stale_root, "qlie", {}, user).main.path == stale_legacy, "Marked fallback remains authoritative before migration")
    check(Locations.qlie_save_dir(stale_root, user) == stale_root.path_join("SaveData"), "Active fallback replaces the stale local bank as a whole")
    check(FileAccess.get_file_as_string(stale_root.path_join("SaveData/story.svd")) == "fallback progress" and not FileAccess.file_exists(stale_root.path_join("SaveData/old-sidecar.bmp")), "Migration preserves the active slot without mixing stale sidecars")
    var stale_directory := DirAccess.open(stale_root)
    stale_directory.include_hidden = true
    var retained := false
    for directory in stale_directory.get_directories():
        if directory.begins_with(".aether-save-backup-"):
            retained = FileAccess.get_file_as_string(stale_root.path_join(directory).path_join("story.svd")) == "old local slot"
    check(retained, "The original stale local bank is retained as a sibling backup")
    put(stale_root.path_join("SaveData/story.svd"), "latest local progress".to_utf8_buffer())
    check(Locations.qlie_save_dir(stale_root, user) == stale_root.path_join("SaveData") and FileAccess.get_file_as_string(stale_root.path_join("SaveData/story.svd")) == "latest local progress", "A completed migration is never repeated over new local progress")
    check(Locations.resolve(stale_root, "qlie", {}, user).main.path == stale_root.path_join("SaveData"), "Export switches to the completed local migration")
    var second_game := root.path_join("second-read-only-game")
    put(second_game.path_join("SaveData"), bytes)
    check(Locations.qlie_legacy_directory(second_game, user) != bank, "Legacy fallback saves remain isolated by game")
    var clannad := root.path_join("clannad")
    var chinese_bank := clannad.path_join("savedata_zh")
    var default_bank := clannad.path_join("savedata")
    put(chinese_bank.path_join("0000.sav"), bytes)
    put(default_bank.path_join("krkr.console.log"), bytes)
    for for_write in [false, true]:
        check(Locations.resolve(clannad, "siglus", {}, user, for_write).main.path == chinese_bank, "Siglus uses the installed Chinese save bank")
    put(default_bank.path_join("0009.sav"), bytes)
    check(Locations.resolve(clannad, "siglus", {}, user, true).main.path == default_bank, "Siglus keeps existing Aether slots in the selected bank")
    var kanon := root.path_join("kanon")
    var kanon_route := Locations.launch_location(kanon, "siglus", {"runtime": "avg32", "root": kanon})
    check(Locations.resolve(kanon_route.root, kanon_route.engine, {}, user).main.path == kanon.path_join("savedata/avg32"), "An older Kanon entry exports from the AVG32 bank")
    put(root.path_join("alice/Game.ain"), bytes)
    resolved = Locations.resolve(root.path_join("alice"), "xsystem4", {}, user)
    var alice_bank: String = resolved.main.path
    check(alice_bank.begins_with(root.path_join("alice/savedata/xsystem4") + "/"), "System4 selects a game-local bank")
    var alice_legacy := user.path_join("xsystem4").path_join(alice_bank.get_file())
    put(alice_legacy.path_join("slot.sav"), bytes)
    check(Locations.resolve(root.path_join("alice"), "xsystem4", {}, user).main.path == alice_legacy, "Export can read identified saves before migration")
    check(Locations.resolve(root.path_join("alice"), "xsystem4", {}, user, true).main.path == alice_bank, "Import never writes to the legacy bank")
    check(Locations.resolve(root.path_join("other"), "minori", {}, user).main.path == root.path_join("other/savedata/minori"), "Never expose Minori shared saves in a game archive")
    for file in ["script.cls", "system.cpk", "model.cpk"]:
        put(root.path_join("mages/" + file), bytes)
    resolved = Locations.resolve(root.path_join("mages"), "mages", {}, user)
    check(resolved.main.path == root.path_join("mages/savedata/mages/saves/rne"), "MAGES exports only the detected game's profile")
    put(root.path_join("rfvp/story.hcb"), bytes)
    put(root.path_join("rfvp/aether_config.json"), '{"text":{"encoding":"GBK"}}'.to_utf8_buffer())
    var gbk := Locations.resolve(root.path_join("rfvp"), "rfvp", {"launchFile": "story.hcb"}, user)
    put(root.path_join("rfvp/aether_config.json"), '{"text":{"encoding":"CP932"}}'.to_utf8_buffer())
    var sjis := Locations.resolve(root.path_join("rfvp"), "rfvp", {"launchFile": "story.hcb"}, user)
    check(gbk.main.path != sjis.main.path, "RFVP follows the configured encoding's actual save bank")
    # Portable RFVP banks hash a NUL, the relative HCB, another NUL and the Rust Nls name.
    var portable_banks := {"CP949": "6aca65af097f6fa2", "BIG5": "eac11d7a62ab7600"}
    for encoding: String in portable_banks:
        put(root.path_join("rfvp/aether_config.json"), JSON.stringify({"text": {"encoding": encoding}}).to_utf8_buffer())
        var rfvp_bank := Locations.resolve(root.path_join("rfvp"), "rfvp", {"launchFile": "story.hcb"}, user)
        check(rfvp_bank.main.path == root.path_join("rfvp/savedata/rfvp").path_join(portable_banks[encoding]), "RFVP save bank uses the Rust encoding name")
    var allowed_bank := {"main": {"path": root.path_join("wa2"), "files": ["save_00.sav"]}}
    put(root.path_join("wa2/save_00.sav"), bytes)
    put(root.path_join("wa2/game.dat"), "private assets".to_utf8_buffer())
    if OS.get_name() != "Windows":
        fixture.create_link(other, root.path_join("wa2/unrelated-assets"))
    var limited := root.path_join("limited.zip")
    check(Archive.export_zip("WA2", "wa2", allowed_bank, limited).get("count") == 1, "Root-level saves do not traverse assets or unrelated links")
    print("Save archive failures: %d" % failures)
    quit(0 if failures == 0 else 1)
