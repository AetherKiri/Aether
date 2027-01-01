extends SceneTree

const Locations := preload("res://scripts/game_save_locations.gd")
const Storage := preload("res://scripts/game_save_storage.gd")

var failures := 0

func _expect(condition: bool, message: String) -> void:
    if not condition:
        failures += 1
        printerr(message)

func _write(path: String, data: String) -> void:
    _expect(DirAccess.make_dir_recursive_absolute(path.get_base_dir()) == OK, "Create fixture parent: " + path)
    var file := FileAccess.open(path, FileAccess.WRITE)
    _expect(file != null, "Create fixture file: " + path)
    if file != null:
        file.store_string(data)
        file.close()

func _check_native(base: String, app: String) -> void:
    var fixtures := {"system3": "ADISK.DAT", "xsystem35": "ADISK.ALD", "xsystem4": "test.AIN"}
    var native_keys := {"system3": "804d8907e2eaf130", "xsystem35": "aebfa565b5a5d2c5", "xsystem4": "df7747fda48dd815"}
    _expect(Locations._hex64(-1) == "ffffffffffffffff" and Locations._hex64(1, false) == "1", "Use native unsigned hex for save identities")
    for engine: String in fixtures:
        var game := base.path_join(engine)
        _write(game.path_join(String(fixtures[engine])), engine + " synthetic script")
        var key := Locations._script_identity(game, engine)
        _expect(key == native_keys[engine], engine + " matches the native legacy script identity")
        var legacy := app.path_join(engine).path_join(key)
        _write(legacy.path_join("slot.sav"), engine + " legacy slot")
        _write(legacy.path_join("cache/disposable"), "not a save")
        var prepared := Locations.prepare_native_writable_root(game, engine, app)
        var bank := game.path_join("savedata").path_join(engine).path_join(key)
        _expect(prepared.error == "" and prepared.path == game.path_join("savedata"), engine + " native writable root")
        _expect(Locations.resolve(game, engine, {}, app).get("main", {}).get("path") == bank, engine + " export uses local bank")
        _expect(FileAccess.get_file_as_string(bank.path_join("slot.sav")) == engine + " legacy slot", engine + " migrated bytes")
        _expect(not FileAccess.file_exists(bank.path_join("cache/disposable")), engine + " cache excluded")
        _expect(FileAccess.get_file_as_string(legacy.path_join("slot.sav")) == engine + " legacy slot", engine + " original retained")
        _write(bank.path_join("slot.sav"), "local progress")
        _write(legacy.path_join("slot.sav"), "newer app copy")
        Locations.prepare_native_writable_root(game, engine, app)
        _expect(FileAccess.get_file_as_string(bank.path_join("slot.sav")) == "local progress", engine + " reopen preserves local progress")

    var live := base.path_join("LiveMaker")
    _write(live.path_join("save.dat"), "original")
    var live_bank: Dictionary = Locations.resolve(live + "/", "livemaker", {}, app).main
    _expect(live_bank.path == app.path_join("livemaker/saves").path_join(live.sha256_text().left(20)), "Locate the per-game LiveMaker bank")
    _expect(live_bank.files == ["save.dat"], "Export only the player-owned LiveMaker archive")
    _expect(Locations.resolve(live, "livemaker", {}, app, true).main.path == live_bank.path, "Import and export use the same LiveMaker bank")
    _expect(FileAccess.get_file_as_string(live.path_join("save.dat")) == "original", "Keep the original LiveMaker save")

    var mages := base.path_join("mages")
    for name in ["script.mpk", "system.mpk", "bg1.mpk"]:
        _write(mages.path_join(String(name)), "fixture")
    _write(app.path_join("saves/mo8/slot.sav"), "mo8")
    _write(app.path_join("saves/mo6tw/other.sav"), "other profile")
    var prepared := Locations.prepare_native_writable_root(mages, "mages", app)
    _expect(prepared.error == "" and prepared.path == mages.path_join("savedata/mages"), "MAGES scoped writable root")
    _expect(FileAccess.get_file_as_string(mages.path_join("savedata/mages/saves/mo8/slot.sav")) == "mo8", "MAGES selected profile migrated")
    _expect(not FileAccess.file_exists(mages.path_join("savedata/mages/saves/mo6tw/other.sav")), "MAGES does not copy another title")

    var minori := base.path_join("minori")
    _write(minori.path_join("game.txt"), "fixture")
    _write(app.path_join("save/slot-01.sav"), "unattributed slot")
    _write(app.path_join("system.dat"), "unattributed global")
    prepared = Locations.prepare_native_writable_root(minori, "minori", app)
    _expect(prepared.error == "" and prepared.path == minori.path_join("savedata/minori"), "Minori starts an isolated local bank")
    _expect(not FileAccess.file_exists(String(prepared.path).path_join("save/slot-01.sav")), "Minori shared old slot not auto-assigned")
    _expect(FileAccess.get_file_as_string(app.path_join("system.dat")) == "unattributed global", "Minori preserves shared legacy files")
    _write(app.path_join("save/slot-02.sav"), "MINORISV recognized slot")
    _write(app.path_join("save/unrelated.dat"), "unrelated file")
    var recovered := Locations.recover_minori_legacy(minori, app)
    _expect(recovered.error == "", "Confirmed Minori recovery can fill an empty bank")
    var bank := minori.path_join("savedata/minori")
    _expect(FileAccess.get_file_as_string(bank.path_join("save/slot-02.sav")) == "MINORISV recognized slot", "Recover the confirmed legacy slot")
    _expect(not FileAccess.file_exists(bank.path_join("save/slot-01.sav")) and not FileAccess.file_exists(bank.path_join("save/unrelated.dat")), "Do not copy unrecognized files from the shared store")
    _write(bank.path_join("save/slot-02.sav"), "current progress")
    _expect(Locations.recover_minori_legacy(minori, app).error != "", "Recovery refuses to merge an existing bank")
    _expect(FileAccess.get_file_as_string(bank.path_join("save/slot-02.sav")) == "current progress", "Recovery does not overwrite local progress")

func _check_local_savedata(base: String, app: String) -> void:
    var unlock_files := {
        "csystem": "gsave00.dat", "malie": "cgmode.dat", "eagls": "GlobalSave.sav",
    }
    for engine in ["silky", "nekosdk", "csystem", "malie", "eagls"]:
        var game := base.path_join(engine)
        var bank := game.path_join("savedata")
        var progress := String(unlock_files.get(engine, "progress.bin"))
        if unlock_files.has(engine):
            _write(game.path_join("全CG存档").path_join(progress), "original")
        _write(bank.path_join(progress), "progress")
        var prepared := Locations.prepare_native_writable_root(game, engine, app)
        _expect(prepared.error == "" and prepared.path == bank, engine + " uses the local savedata directory")
        _expect(Locations.resolve(game, engine, {}, app).main.path == bank, engine + " exports the active bank")
        _expect(FileAccess.get_file_as_string(bank.path_join(progress)) == "progress", engine + " preserves local progress")

func _check_kaguya(base: String, app: String) -> void:
    var game := base.path_join("kaguya")
    var legacy := app.path_join("kaguya").path_join(game.sha256_text())
    _write(game.path_join("Save/secret.ini"), "original progress")
    _write(legacy.path_join("Save/qsave01.dat"), "previous quicksave")
    _write(legacy.path_join("profile.json"), "previous profile")
    var prepared := Locations.prepare_native_writable_root(game, "kaguya", app)
    var bank := game.path_join("savedata")
    _expect(prepared.error == "" and prepared.path == bank, "KaGuYa writes directly to game/savedata")
    _expect(FileAccess.get_file_as_string(bank.path_join("Save/qsave01.dat")) == "previous quicksave", "KaGuYa keeps the previous installation's save bank")
    _write(bank.path_join("secret.ini"), "imported full CG")
    _expect(Locations.prepare_import(game, "kaguya", {}, app) == "", "KaGuYa prepares the local bank for cloud import")
    _expect(Locations.resolve(game, "kaguya", {}, app).main.path == bank, "KaGuYa exports from the same bank as the player")
    _expect(FileAccess.get_file_as_string(bank.path_join("secret.ini")) == "imported full CG", "An explicit local unlock file survives launch")
    var other := base.path_join("kaguya-original")
    _write(other.path_join("Save/save01_01.dat"), "original slot")
    prepared = Locations.prepare_native_writable_root(other, "kaguya", app)
    _expect(prepared.error == "" and FileAccess.get_file_as_string(other.path_join("savedata/save01_01.dat")) == "original slot", "A new KaGuYa bank imports native slots when there is no Aether profile")
    for folder in ["SAVE", "save"]:
        var source := base.path_join("kaguya-upper" if folder == "SAVE" else "kaguya-lower")
        var original := source.path_join(folder)
        _write(original.path_join("progress.dat"), "installation progress")
        _expect(Locations._native_bank(source, "kaguya", app).legacy == original, "KaGuYa preserves the spelling of " + folder)
        prepared = Locations.prepare_native_writable_root(source, "kaguya", app)
        var progress := source.path_join("savedata/progress.dat")
        _expect(prepared.error == "" and FileAccess.get_file_as_string(progress) == "installation progress", "KaGuYa imports progress from " + folder)
        _write(progress, "local progress")
        prepared = Locations.prepare_native_writable_root(source, "kaguya", app)
        _expect(prepared.error == "" and FileAccess.get_file_as_string(progress) == "local progress", "KaGuYa does not reimport " + folder + " over local progress")

func _check_tyrano(base: String, app: String) -> void:
    var game := app.path_join("games/tyrano")
    var old := app.path_join("tyrano_saves").path_join("user://games/tyrano".sha256_text())
    _write(game.path_join("index.html"), "fixture")
    _write(old.path_join("local_storage.json.bak"), '{"slot":"committed"}')
    _write(old.path_join("local_storage.json"), '{"slot":"replacement"}')
    _write(old.path_join("local_storage.json.new"), 'incomplete')
    var prepared := Locations.prepare_tyrano(game, app)
    var path := game.path_join("savedata/tyranoscript/local_storage.json")
    _expect(prepared.error == "" and FileAccess.get_file_as_string(path) == '{"slot":"committed"}', "Tyrano recovers the committed Android AtomicFile value")
    _expect(not FileAccess.file_exists(path + ".new") and FileAccess.file_exists(old.path_join("local_storage.json.new")), "Tyrano leaves unfinished legacy writes alone")
    var moved := base.path_join("moved")
    _expect(DirAccess.rename_absolute(game, moved) == OK, "Move the whole game directory")
    prepared = Locations.prepare_tyrano(moved, app)
    _expect(prepared.error == "" and FileAccess.get_file_as_string(String(prepared.path).path_join("local_storage.json")) == '{"slot":"committed"}', "Tyrano can load after the game moves")

func _check_blocked_and_wa2(base: String, app: String) -> void:
    var game := base.path_join("wa2")
    _write(game.path_join("savedata"), "block the directory")
    _write(game.path_join("save_Q.sav"), "native slot")
    _write(app.path_join("wa2/sysflags.bin"), "legacy flags")
    _write(app.path_join("wa2/audio-cache/track.pcm"), "cache")
    var blocked := Locations.prepare_wa2_flags(game, app)
    _expect(blocked.path == "" and blocked.error != "", "A blocked destination never becomes a legacy write target")
    _expect(FileAccess.get_file_as_string(app.path_join("wa2/sysflags.bin")) == "legacy flags", "Migration failure keeps the source")
    _expect(DirAccess.remove_absolute(game.path_join("savedata")) == OK, "Remove migration obstruction")
    var prepared := Locations.prepare_wa2_flags(game, app)
    var flags := game.path_join("savedata/wa2/sysflags.bin")
    _expect(prepared.error == "" and FileAccess.get_file_as_string(flags) == "legacy flags", "WA2 migration retries")
    _expect(not DirAccess.dir_exists_absolute(game.path_join("savedata/wa2/audio-cache")), "Audio cache stays out of game-local saves")
    _expect(FileAccess.get_file_as_string(game.path_join("save_Q.sav")) == "native slot", "Native WA2 slot remains unchanged")
    _expect(DirAccess.remove_absolute(flags) == OK, "Simulate deleted local flags")
    Locations.prepare_wa2_flags(game, app)
    _expect(not FileAccess.file_exists(flags), "A completed bank does not resurrect deleted saves")

func _check_rfvp_alias(base: String, app: String) -> void:
    # Creating a symlink on Windows can require Developer Mode or elevated privileges.
    if OS.get_name() not in ["Linux", "macOS"]:
        return
    var game := base.path_join("rfvp")
    var story := {"launchFile": "input.hcb", "rfvpEncoding": "sjis"}
    var alias := {"launchFile": "alias.hcb", "rfvpEncoding": "sjis"}
    _write(game.path_join("input.hcb"), "synthetic script")
    _write(base.path_join("outside.hcb"), "outside the game")
    var directory := DirAccess.open(game)
    _expect(directory.create_link("input.hcb", game.path_join("alias.hcb")) == OK, "Create a relative HCB alias")
    _expect(directory.create_link("../outside.hcb", game.path_join("outside.hcb")) == OK, "Create an out-of-game HCB alias")
    var direct := Locations.resolve(game, "rfvp", story, app, true)
    _expect(not direct.is_empty(), "Resolve the original RFVP save bank")
    if direct.is_empty():
        return
    var bank := String(direct.main.path)
    _expect(bank == game.path_join("savedata/rfvp/03039d9aee24b3a8"), "Match the native provider's portable save identity")
    _write(bank.path_join("save/slot.sav"), "current progress")
    _expect(Locations.resolve(game, "rfvp", alias, app) == direct, "HCB alias exports from the real script bank")
    _expect(Locations.prepare_import(game, "rfvp", alias, app) == "", "HCB alias imports into the existing bank without another launch")
    _expect(Locations.resolve(game, "rfvp", {"launchFile": "outside.hcb"}, app).is_empty(), "An out-of-game HCB alias has no save bank")

func _check_unity(base: String, app: String) -> void:
    var game := base.path_join("unity-game")
    var bank := game.path_join("savedata/unity")
    DirAccess.make_dir_recursive_absolute(game)
    var identity := preload("res://scripts/game_cache.gd").directory(app, game).get_file()
    var previous := app.path_join("unity/saves").path_join(identity)
    var slot := "SaveData/slot1.dat"
    _write(previous.path_join(slot), "previous")
    _expect(Locations.resolve(game, "unity", {}, app).main.path == previous, "Export existing Unity saves before first launch")
    _expect(Locations.prepare_import(game, "unity", {}, app).is_empty(), "Migrate before restoring a Unity archive")
    var prepared := Locations.prepare_unity(game, app)
    _expect(prepared.error == "" and prepared.path == bank, "Open the migrated Unity bank in the game folder")
    _expect(FileAccess.get_file_as_string(bank.path_join(slot)) == "previous", "Preserve the original Unity slot tree")
    _write(bank.path_join(slot), "edited by user")
    _expect(Locations.prepare_unity(game, app).path == bank, "Reopen the portable bank")
    _expect(FileAccess.get_file_as_string(bank.path_join(slot)) == "edited by user", "Preserve edited Unity slots")
    _expect(FileAccess.get_file_as_string(previous.path_join(slot)) == "previous", "Preserve the previous Unity bank")
    _expect(Locations.resolve(game, "unity", {}, app, true).main.path == bank, "Import and play share one Unity bank")
    var pc_game := base.path_join("unity-with-pc-saves")
    _write(pc_game.path_join("SaveData/slot02.dat"), "Windows progress")
    var pc_bank := Locations.prepare_unity(pc_game, app)
    var pc_slot := String(pc_bank.path).path_join("SaveData/slot02.dat")
    _expect(FileAccess.get_file_as_string(pc_slot) == "Windows progress", "Seed an existing Windows SaveData folder")
    _expect(not DirAccess.dir_exists_absolute(String(pc_bank.path).path_join("SaveData/unity")), "Do not recursively import the game's own bank")
    _write(pc_slot, "changed after import")
    Locations.prepare_unity(pc_game, app)
    _expect(FileAccess.get_file_as_string(pc_slot) == "changed after import", "Keep edits on the next launch")
    var blocked := base.path_join("unity-readonly")
    _write(blocked.path_join("savedata"), "existing file")
    _expect(not String(Locations.prepare_unity(blocked, app).error).is_empty(), "Report an unavailable game-local Unity bank")

func _initialize() -> void:
    var temp := DirAccess.create_temp("aether-game-local-saves")
    if temp == null:
        printerr("Could not create save test fixture")
        quit(1)
        return
    var base := temp.get_current_dir()
    var app := base.path_join("app")
    _check_native(base, app)
    _check_local_savedata(base, app)
    for runtime in ["ats", "tmrhiro"]:
        var root := base.path_join(runtime)
        var bank := root.path_join("savedata")
        _write(root.path_join("save/original"), "Windows")
        var prepared := Locations.prepare_native_writable_root(root, runtime, app)
        _expect(prepared.error == "" and prepared.path == bank, "Local save directory for " + runtime)
        _expect(Locations.resolve(root, runtime, {}, app).main.path == bank, "Matching export for " + runtime)
        _expect(FileAccess.get_file_as_string(root.path_join("save/original")) == "Windows", "Native progress for " + runtime)
    _check_kaguya(base, app)
    _check_tyrano(base, app)
    _check_blocked_and_wa2(base, app)
    _check_rfvp_alias(base, app)
    _check_unity(base, app)
    if failures == 0:
        print("Game-local save migration checks passed")
    quit(0 if failures == 0 else 1)
