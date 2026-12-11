extends SceneTree

const Archive := preload("res://scripts/game_save_archive.gd")
const Locations := preload("res://scripts/game_save_locations.gd")
const YurisOptions := preload("res://scripts/yuris_engine_options.gd")
const SystemCOptions := preload("res://scripts/systemc_engine_options.gd")
const RenpyStorage := preload("res://scripts/renpy_save_storage.gd")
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

func forged(path: String, name: String, entry: String, bytes: PackedByteArray, digest: String = "", engine: String = "catsystem2") -> void:
    var hash := HashingContext.new()
    hash.start(HashingContext.HASH_SHA256)
    hash.update(bytes)
    var manifest := {"format": "aether-saves", "version": 1, "game_name": name, "engine": engine,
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

func check_softpal_precedence(root: String) -> void:
    var game := root.path_join("softpal")
    var local := game.path_join("savedata/softpal")
    var user := root.path_join("user")
    check(DirAccess.make_dir_absolute(game) == OK, "Create SoftPal project")
    check(Locations._softpal_allows_legacy_export(game), "A missing game bank permits scoped SoftPal export")
    check(DirAccess.make_dir_recursive_absolute(local) == OK, "Create an empty SoftPal bank")
    check(Locations._softpal_allows_legacy_export(game), "An empty game bank permits scoped SoftPal export")
    var marker := local.path_join(".aether-local-bank-v1")
    put(marker, "Aether game-local save bank 1\n".to_utf8_buffer())
    check(not Locations._softpal_allows_legacy_export(game) and Locations.resolve(game, "softpal", {}, user).main.path == local,
        "A cleared local SoftPal bank never falls back to old slots")
    DirAccess.remove_absolute(marker)
    var save := local.path_join("save000.dat")
    put(save, "New SoftPal checkpoint".to_utf8_buffer())
    check(Locations.resolve(game, "softpal", {}, user).main.path == local, "Present SoftPal saves take precedence")
    check(Locations.resolve(game, "softpal", {}, user, true).main.path == local, "Restore always targets the game-local bank")
    DirAccess.remove_absolute(save)
    DirAccess.remove_absolute(local)
    put(local, "Conflicting file".to_utf8_buffer())
    check(not Locations._softpal_allows_legacy_export(game), "A non-directory bank does not fall back to legacy")
    DirAccess.remove_absolute(local)
    if OS.get_name() != "Windows":
        var destination := root.path_join("softpal-linked-bank")
        check(DirAccess.make_dir_absolute(destination) == OK and fixture.create_link(destination, local) == OK,
            "Create a linked SoftPal bank fixture")
        check(not Locations._softpal_allows_legacy_export(game), "A linked SoftPal bank does not fall back to legacy")
        DirAccess.remove_absolute(local)
        DirAccess.remove_absolute(local.get_base_dir())
        check(fixture.create_link(destination, local.get_base_dir()) == OK, "Create a linked SoftPal parent fixture")
        check(not Locations._softpal_allows_legacy_export(game), "A linked save parent does not fall back to legacy")

func check_softpal_archive_names(root: String) -> void:
    var old := root.path_join("user/SoftPal/00000000")
    var bytes := PackedByteArray([0, 1, 128, 255])
    put(old.path_join("Save000.DAT"), bytes)
    put(old.path_join("unrelated.bin"), "Unrelated data".to_utf8_buffer())
    var archive := root.path_join("softpal.zip")
    var selected := {"path": old, "files": ["Save000.DAT"], "export_names": {"Save000.DAT": "save000.dat"}}
    var result := Archive.export_zip("SoftPal", "softpal", {"main": selected}, archive)
    check(result.ok and result.count == 1, "Export includes only allowlisted SoftPal files")
    var zip := ZIPReader.new()
    if zip.open(archive) != OK:
        check(false, "Open the scoped SoftPal save archive")
        return
    check(zip.read_file("main/save000.dat", true) == bytes and not zip.file_exists("main/Save000.DAT", true),
        "Legacy disk spelling becomes the portable SoftPal filename")
    zip.close()
    check(FileAccess.get_file_as_bytes(old.path_join("Save000.DAT")) == bytes, "Export keeps the scoped source intact")

func check_tyrano_committed_archive(root: String) -> void:
    var user := root.path_join("tyrano-user")
    var game := user.path_join("Games/Tyrano")
    var local := game.path_join("savedata/tyranoscript")
    var legacy := user.path_join("tyrano_saves").path_join("user://Games/Tyrano".sha256_text())
    var name := "local_storage.json"
    var committed := '{"slot":"committed"}'.to_utf8_buffer()
    var obsolete := '{"slot":"uncommitted"}'.to_utf8_buffer()
    var archive := root.path_join("tyrano.zip")
    put(legacy.path_join(name), obsolete)
    put(legacy.path_join(name + ".bak"), committed)
    put(legacy.path_join(name + ".new"), obsolete)
    put(user.path_join("tyrano_saves/unrelated").path_join(name), obsolete)
    check(DirAccess.make_dir_recursive_absolute(local) == OK, "Create an empty Tyrano local bank")
    var exporting := Locations.resolve(game, "tyranoscript", {}, user)
    check(Archive.export_zip("Tyrano", "tyranoscript", exporting, archive).get("count") == 1,
        "A truly empty local bank exports the scoped committed Tyrano value")
    var zip := ZIPReader.new()
    if zip.open(archive) == OK:
        var files := Array(zip.get_files()).filter(func(path: String) -> bool: return not path.ends_with("/"))
        files.sort()
        check(zip.read_file("main/" + name) == committed and files == [Archive.MANIFEST, "main/" + name],
            "The archive contains only the committed bytes at their portable name")
        zip.close()
    else:
        check(false, "Open the committed Tyrano archive")
    check(FileAccess.get_file_as_bytes(legacy.path_join(name)) == obsolete
        and FileAccess.get_file_as_bytes(legacy.path_join(name + ".bak")) == committed
        and FileAccess.get_file_as_bytes(legacy.path_join(name + ".new")) == obsolete
        and DirAccess.get_files_at(local).is_empty(), "Export leaves the old bank and empty local bank intact")
    DirAccess.remove_absolute(legacy.path_join(name))
    exporting = Locations.resolve(game, "tyranoscript", {}, user)
    check(Archive.export_zip("Tyrano", "tyranoscript", exporting, root.path_join("tyrano-backup-only.zip")).get("count") == 1,
        "A .bak file is sufficient when it is the only committed Tyrano value")

    var marker := local.path_join(".aether-local-bank-v1")
    put(marker, PackedByteArray([1]))
    exporting = Locations.resolve(game, "tyranoscript", {}, user)
    check(Archive.export_zip("Tyrano", "tyranoscript", exporting, root.path_join("tyrano-cleared.zip")).get("error") == "no_saves",
        "The local marker prevents resurrection of a cleared Tyrano save")
    put(local.path_join(name), obsolete)
    check(Locations.resolve(game, "tyranoscript", {}, user).main.path == local,
        "Populated local Tyrano banks stay authoritative")
    var restoring := Locations.resolve(game, "tyranoscript", {}, user, true)
    check(restoring.main.path == local and restoring.main.files == [name], "Use the unchanged canonical restore target")
    var restored := Archive.import_zip("Tyrano", "tyranoscript", restoring, archive, root.path_join("tyrano-before.zip"))
    check(restored.get("ok") and FileAccess.get_file_as_bytes(local.path_join(name)) == committed,
        "The portable archive restores to the normal Tyrano save file")

    DirAccess.remove_absolute(local.path_join(name))
    DirAccess.remove_absolute(marker)
    DirAccess.remove_absolute(legacy.path_join(name + ".bak"))
    exporting = Locations.resolve(game, "tyranoscript", {}, user)
    check(Archive.export_zip("Tyrano", "tyranoscript", exporting, root.path_join("tyrano-new-only.zip")).get("error") == "no_saves",
        "The unfinished .new file and other games' banks stay out of the archive")
    if OS.get_name() in ["Linux", "macOS"]:
        DirAccess.remove_absolute(local)
        check(fixture.create_link(legacy, local) == OK, "Create a linked Tyrano bank fixture")
        exporting = Locations.resolve(game, "tyranoscript", {}, user)
        check(Archive.export_zip("Tyrano", "tyranoscript", exporting, root.path_join("tyrano-linked.zip")).get("error") == "unsafe_path",
            "A redirected local bank cannot select another Tyrano bank")
        DirAccess.remove_absolute(local)

func check_tyrano_initialized_restore(root: String) -> void:
    var user := root.path_join("tyrano-user")
    var game := root.path_join("tyrano-initialized")
    var local := game.path_join("savedata/tyranoscript")
    var canonical := local.path_join("local_storage.json")
    var partial := canonical + ".new"
    var committed := canonical + ".bak"
    var marker := local.path_join(".aether-local-bank-v1")
    var before := {
        canonical: '{"slot":"stale base"}'.to_utf8_buffer(),
        partial: '{"slot":"unfinished"}'.to_utf8_buffer(),
        committed: '{"slot":"committed before restore"}'.to_utf8_buffer(),
        marker: "Aether game-local save bank 1\n".to_utf8_buffer(),
    }
    for path: String in before:
        put(path, before[path])
    var exporting := Locations.resolve(game, "tyranoscript", {}, user)
    var exported := root.path_join("tyrano-initialized-export.zip")
    var zip := ZIPReader.new()
    check(Archive.export_zip("Tyrano", "tyranoscript", exporting, exported).get("count") == 1,
        "The initialized bank exports one committed save")
    if zip.open(exported) == OK:
        check(zip.read_file("main/local_storage.json") == before[committed], "Export reads the initialized bank's .bak")
        zip.close()
    else:
        check(false, "Open the initialized Tyrano export")

    var incoming := '{"slot":"restored"}'.to_utf8_buffer()
    var valid := root.path_join("tyrano-initialized-incoming.zip")
    var invalid := root.path_join("tyrano-initialized-invalid.zip")
    var backup := root.path_join("tyrano-initialized-previous.zip")
    forged(valid, "Tyrano", "main/local_storage.json", incoming, "", "tyranoscript")
    forged(invalid, "Tyrano", "main/local_storage.json", incoming, "wrong checksum", "tyranoscript")
    var restoring := Locations.resolve(game, "tyranoscript", {}, user, true)
    check(Archive.import_zip("Tyrano", "tyranoscript", restoring, invalid, backup).get("error") == "invalid_archive"
        and Archive.import_zip("Other game", "tyranoscript", restoring, valid, backup).get("error") == "different_game"
        and not FileAccess.file_exists(backup), "Rejected Tyrano archives never produce a backup")
    for path: String in before:
        check(FileAccess.get_file_as_bytes(path) == before[path], "Rejected Tyrano archives preserve " + path.get_file())

    var blocked := committed + ".aether-restore-old"
    put(blocked, "occupied".to_utf8_buffer())
    check(Archive.import_zip("Tyrano", "tyranoscript", restoring, valid, backup).get("error") == "write_failed",
        "A blocked final backup retirement fails the transaction")
    for path: String in before:
        check(FileAccess.get_file_as_bytes(path) == before[path], "A failed retirement rolls back " + path.get_file())
    check(FileAccess.get_file_as_string(blocked) == "occupied" and not FileAccess.file_exists(partial + ".aether-restore-old"),
        "Rollback preserves the blocker and reverses the earlier unfinished update retirement")
    DirAccess.remove_absolute(blocked)

    var restored := Archive.import_zip("Tyrano", "tyranoscript", restoring, valid, backup)
    check(restored.get("ok") and restored.get("count") == 1 and restored.get("backup") == backup,
        "Replacing a Tyrano bank creates one portable committed backup")
    check(FileAccess.get_file_as_bytes(canonical) == incoming and not FileAccess.file_exists(committed)
        and not FileAccess.file_exists(partial) and FileAccess.get_file_as_bytes(marker) == before[marker],
        "The incoming base survives AtomicFile reopen and keeps the local marker")
    if zip.open(backup) == OK:
        check(zip.read_file("main/local_storage.json") == before[committed], "The previous archive stores the committed .bak under the canonical name")
        zip.close()
    else:
        check(false, "Open the previous committed Tyrano backup")

    if OS.get_name() in ["Linux", "macOS"]:
        check(fixture.create_link(canonical, partial) == OK, "Create a linked Tyrano sidecar")
        var unexpected := root.path_join("tyrano-unsafe-sidecar-backup.zip")
        check(Archive.import_zip("Tyrano", "tyranoscript", restoring, valid, unexpected).get("error") == "unsafe_path"
            and not FileAccess.file_exists(unexpected) and fixture.is_link(partial), "Unsafe AtomicFile sidecars are never retired")
        DirAccess.remove_absolute(partial)

    for path: String in [committed, partial]:
        put(path, before[path])
    var unrestricted := {"main": {"path": local}}
    var utility := Archive.import_zip("Tyrano", "tyranoscript", unrestricted, valid, backup)
    check(utility.get("ok") and FileAccess.get_file_as_bytes(committed) == before[committed]
        and FileAccess.get_file_as_bytes(partial) == before[partial],
        "Unrestricted archive callers keep the existing sidecar behavior")

func check_advhd_local_archive(root: String) -> void:
    var game := root.path_join("advhd")
    var local := game.path_join("savedata")
    var user := root.path_join("user")
    var archive := root.path_join("advhd.zip")
    var marker := ".aether-advhd-migrated"
    var temporary := marker + ".tmp"
    var contents := "1\n".to_utf8_buffer()
    put(local.path_join(marker), contents)
    put(local.path_join(temporary), contents)
    var export := Locations.resolve(game, "advhd", {}, user)
    check(export.main.path == local, "ADVHD falls back to the game-local save bank")
    check(Archive.export_zip("ADVHD", "advhd", export, archive).get("error") == "no_saves",
        "ADVHD migration markers alone do not produce a save archive")
    var restore := Locations.resolve(game, "advhd", {}, user, true)
    check(restore.main.path == local and marker not in restore.main.exclude and temporary not in restore.main.exclude,
        "ADVHD restore retains the previous local bank settings")
    var slot := "0-1.advsave"
    var save := PackedByteArray([0, 1, 128, 255])
    put(local.path_join(slot), save)
    var result := Archive.export_zip("ADVHD", "advhd", export, archive)
    check(result.ok and result.count == 1, "ADVHD backs up the local slot without its migration markers")
    var zip := ZIPReader.new()
    if zip.open(archive) == OK:
        check(zip.read_file("main/" + slot) == save and zip.file_exists(Archive.MANIFEST)
            and not zip.file_exists("main/" + marker) and not zip.file_exists("main/" + temporary),
            "The ADVHD archive contains the original slot and omits both migration markers")
        zip.close()
    else:
        check(false, "Open the local ADVHD save archive")
    check(FileAccess.get_file_as_bytes(local.path_join(marker)) == contents
        and FileAccess.get_file_as_bytes(local.path_join(temporary)) == contents,
        "Export preserves both local ADVHD migration markers")

func check_catsystem2_export_bank(root: String) -> void:
    root = Locations._rfvp_resolve_path(root)
    var game := ""
    var key := 0
    for index in range(1024):
        var candidate := root.path_join("cat-%d-story" % index)
        key = Locations._fnv(candidate.to_utf8_buffer(), 1469598103934665603)
        if key < 0:
            game = candidate
            break
    check(not game.is_empty(), "Create a CatSystem2 identity with a high-bit hash")
    if game.is_empty():
        return
    var local := game.path_join("savedata")
    var user := root.path_join("cat-user")
    var legacy := user.path_join("catsystem2/savedata")
    var canonical := legacy.path_join(Locations._hex64(key))
    var signed := legacy.path_join("%016x" % key)
    var slot := "slot0.aecs2"
    put(local, "Blocked local directory".to_utf8_buffer())
    put(canonical.path_join(slot), "Current fallback slot".to_utf8_buffer())
    var has_resolver := ClassDB.class_has_method("AetherRuntimePlayer", "resolve_catsystem2_export_save_bank")
    var exporting := Locations.resolve(game, "catsystem2", {}, user)
    check(exporting.main.path == (canonical if has_resolver else local),
        "The native resolver finds unsigned high-bit saves and the old script still uses the original rule")
    put(signed.path_join(slot), "Older signed slot".to_utf8_buffer())
    exporting = Locations.resolve(game, "catsystem2", {}, user)
    check(exporting.main.path == (canonical if has_resolver else signed),
        "The native canonical bank wins over a competing signed alias")
    check(Locations.resolve(game, "catsystem2", {}, user, true).main.path == signed,
        "CatSystem2 restore retains the previous signed fallback")
    DirAccess.remove_absolute(canonical.path_join(slot))
    DirAccess.remove_absolute(canonical)
    check(Locations.resolve(game, "catsystem2", {}, user).main.path == signed,
        "Export still reads signed-only historical saves")
    DirAccess.remove_absolute(signed.path_join(slot))
    DirAccess.remove_absolute(signed)
    put(legacy.path_join("0000000000000000").path_join(slot), "Other game".to_utf8_buffer())
    check(Locations.resolve(game, "catsystem2", {}, user).main.path == local,
        "A fallback from another game is not selected")
    DirAccess.remove_absolute(local)
    put(local.path_join(slot), "Current local slot".to_utf8_buffer())
    put(canonical.path_join(slot), "Current fallback slot".to_utf8_buffer())
    put(signed.path_join(slot), "Older signed slot".to_utf8_buffer())
    check(Locations.resolve(game, "catsystem2", {}, user).main.path == local,
        "An existing local directory takes precedence over both fallback spellings")

func check_bgi_export_bank(root: String) -> void:
    root = Locations._rfvp_resolve_path(root)
    var game := ""
    var key := 0
    for index in range(1024):
        var candidate := root.path_join("bgi-%d-story" % index)
        key = Locations._fnv(candidate.to_utf8_buffer())
        if key < 0:
            game = candidate
            break
    check(not game.is_empty() and DirAccess.make_dir_absolute(game) == OK, "Create a high-bit BGI game identity")
    if game.is_empty():
        return
    var local := game.path_join("savedata")
    var user := root.path_join("bgi-user")
    var legacy := user.path_join("bgi")
    var canonical := legacy.path_join(Locations._hex64(key, false))
    var signed := legacy.path_join("%x" % key)
    var has_resolver := ClassDB.class_has_method("AetherRuntimePlayer", "resolve_bgi_export_save_bank")
    var database := "BGI.gdb"
    put(canonical.path_join(database), "Native bank".to_utf8_buffer())
    check(Locations.resolve(game, "bgi", {}, user).main.path == (canonical if has_resolver else local),
        "BGI can read the native high-bit key, with the old script fallback when the binding is absent")
    put(signed.path_join(database), "Signed bank".to_utf8_buffer())
    check(Locations.resolve(game, "bgi", {}, user).main.path == (canonical if has_resolver else signed),
        "BGI prefers the current unsigned bank to the older signed alias")
    check(Locations.resolve(game, "bgi", {}, user, true).main.path == signed,
        "BGI restore retains the existing signed fallback")
    check(DirAccess.make_dir_absolute(local) == OK, "Create an empty local BGI bank")
    check(Locations.resolve(game, "bgi", {}, user).main.path == local,
        "An empty local BGI bank remains authoritative")
    var marker := local.path_join(".aether-bgi-migrated")
    put(marker, "Imported\n".to_utf8_buffer())
    check(Locations.resolve(game, "bgi", {}, user).main.path == local,
        "A local BGI migration marker prevents returning to a historical bank")
    DirAccess.remove_absolute(marker)
    DirAccess.remove_absolute(local)
    DirAccess.remove_absolute(canonical.path_join(database))
    DirAccess.remove_absolute(canonical)
    check(Locations.resolve(game, "bgi", {}, user).main.path == signed,
        "BGI still reads a verified signed-only bank")
    DirAccess.remove_absolute(signed.path_join(database))
    DirAccess.remove_absolute(signed)
    var unrelated := legacy.path_join("0000000000000000")
    put(unrelated.path_join(database), "Other title".to_utf8_buffer())
    check(Locations.resolve(game, "bgi", {}, user).main.path == local and not DirAccess.dir_exists_absolute(local),
        "BGI never searches another title's bank or creates a local bank while reading")
    if has_resolver and OS.get_name() != "Windows":
        check(fixture.create_link(unrelated, local) == OK, "Create an unsafe local BGI bank link fixture")
        var linked := Locations.resolve(game, "bgi", {}, user)
        check(Archive.export_zip("BGI", "bgi", linked, root.path_join("bgi-unsafe.zip")).get("error") == "unsafe_path",
            "An unsafe BGI bank error prevents export")

func check_yuris_export_bank(root: String) -> void:
    var game := root.path_join("yuris-game")
    var local := game.path_join("savedata")
    var user := root.path_join("yuris-user")
    var legacy := YurisOptions.legacy_user_directory(user, game)
    var decoy := YurisOptions.legacy_user_directory(user, root.path_join("yuris-neighbor"))
    var slot := PackedByteArray([0, 1, 128, 255])
    var sidecar := PackedByteArray([7, 8, 9])
    put(legacy.path_join("old.sd"), slot)
    put(legacy.path_join("old.sd.yuris"), sidecar)
    put(legacy.path_join("cache/unrelated"), sidecar)
    put(decoy.path_join("old.sd"), "other title".to_utf8_buffer())
    put(local.path_join(".DS_Store"), sidecar)
    put(local.path_join("cache/extracted"), sidecar)
    var export := Locations.resolve(game, "yuris", {}, user)
    var restore := Locations.resolve(game, "yuris", {}, user, true)
    check(restore.main.path == local and YurisOptions.MIGRATION_MARKER not in restore.main.exclude,
        "YU-RIS restore keeps its original local route")
    var archive := root.path_join("yuris-export.zip")
    if not ClassDB.class_has_method("AetherRuntimePlayer", "resolve_yuris_export_save_bank"):
        check(export.main.path == local and Archive.export_zip("YU-RIS", "yuris", export, archive).get("error") == "no_saves",
            "Without the binding YU-RIS keeps the old export location")
        return
    check(export.main.path == legacy and Archive.export_zip("YU-RIS", "yuris", export, archive).get("count") == 2,
        "Metadata-only local storage exposes the scoped YU-RIS slot and sidecar")
    var zip := ZIPReader.new()
    if zip.open(archive) == OK:
        check(zip.read_file("main/old.sd") == slot and zip.read_file("main/old.sd.yuris") == sidecar
            and not zip.file_exists("main/cache/unrelated"), "Archive the exact YU-RIS pair without cache data")
        zip.close()
    else:
        check(false, "Open the scoped YU-RIS archive")
    check(not FileAccess.file_exists(local.path_join("old.sd")) and not FileAccess.file_exists(local.path_join(YurisOptions.MIGRATION_MARKER)),
        "Prelaunch export reads the old bank without running migration")

    var current := root.path_join("yuris-current.zip")
    put(local.path_join(YurisOptions.MIGRATION_MARKER), "Aether save migration 1\n".to_utf8_buffer())
    export = Locations.resolve(game, "yuris", {}, user)
    check(export.main.path == local and Archive.export_zip("YU-RIS", "yuris", export, current).get("error") == "no_saves",
        "A cleared migrated YU-RIS bank does not resurrect old progress or archive its marker")
    DirAccess.remove_absolute(local.path_join(YurisOptions.MIGRATION_MARKER))
    put(local.path_join("current.sd"), "newer local progress".to_utf8_buffer())
    export = Locations.resolve(game, "yuris", {}, user)
    check(export.main.path == local and Archive.export_zip("YU-RIS", "yuris", export, current).get("count") == 1,
        "An established local bank keeps the entire YU-RIS archive local")
    check(FileAccess.get_file_as_bytes(legacy.path_join("old.sd")) == slot
        and FileAccess.get_file_as_bytes(legacy.path_join("old.sd.yuris")) == sidecar, "Export leaves the source pair unchanged")
    if OS.get_name() != "Windows":
        var held := legacy + "-held"
        check(DirAccess.rename_absolute(legacy, held) == OK and fixture.create_link(decoy, legacy) == OK,
            "Create a redirected legacy YU-RIS bank")
        check(Locations.resolve(game, "yuris", {}, user).main.path == local,
            "An unused redirected legacy bank does not mask authoritative local progress")
        DirAccess.remove_absolute(local.path_join("current.sd"))
        export = Locations.resolve(game, "yuris", {}, user)
        check(Archive.export_zip("YU-RIS", "yuris", export, root.path_join("yuris-linked.zip")).get("error") == "unsafe_path",
            "An uninitialized YU-RIS bank cannot read a redirected legacy source")
        DirAccess.remove_absolute(legacy)
        check(DirAccess.rename_absolute(held, legacy) == OK, "Restore the original YU-RIS bank fixture")
        var linked_game := root.path_join("yuris-linked-game")
        check(DirAccess.make_dir_absolute(linked_game) == OK and fixture.create_link(decoy, linked_game.path_join("savedata")) == OK,
            "Create a redirected current YU-RIS bank")
        export = Locations.resolve(linked_game, "yuris", {}, user)
        check(Archive.export_zip("YU-RIS", "yuris", export, root.path_join("yuris-unsafe.zip")).get("error") == "unsafe_path",
            "A redirected local YU-RIS bank fails without exposing another title")

func check_renpy_export_bank(root: String) -> void:
    var game := root.path_join("renpy-game")
    var local := game.path_join("savedata")
    var user := root.path_join("renpy-user")
    var legacy := user.path_join("renpy_saves").path_join(game.sha256_text())
    var slot := PackedByteArray([0, 1, 128, 255])
    var key := "fixture signing material".to_utf8_buffer()
    put(legacy.path_join("slot.save"), slot)
    put(legacy.path_join("sync/slot.save"), slot)
    put(legacy.path_join("_engine/compiled/script.rpyc"), key)
    put(legacy.path_join("security_keys.txt"), key)
    put(legacy.path_join(".aether-save-write-2.tmp"), key)
    put(local.path_join(".DS_Store"), key)
    var export := Locations.resolve(game, "renpy", {}, user)
    var restore := Locations.resolve(game, "renpy", {}, user, true)
    check(restore.main.path == local and RenpyStorage.MIGRATION_MARKER not in restore.main.exclude,
        "RenPy restore keeps its original local bank")
    var archive := root.path_join("renpy-export.zip")
    if not ClassDB.class_has_method("AetherRuntimePlayer", "resolve_renpy_export_save_bank"):
        check(export.main.path == local and Archive.export_zip("RenPy", "renpy", export, archive).get("error") == "no_saves",
            "Old Godot retains its existing RenPy export fallback")
        return
    check(export.main.path == legacy and Archive.export_zip("RenPy", "renpy", export, archive).get("count") == 4,
        "RenPy exports the complete scoped legacy bank when local storage only has system metadata")
    var zip := ZIPReader.new()
    if zip.open(archive) == OK:
        check(zip.read_file("main/slot.save") == slot and zip.read_file("main/sync/slot.save") == slot
            and zip.read_file("main/security_keys.txt") == key and zip.read_file("main/_engine/compiled/script.rpyc") == key
            and not zip.file_exists("main/.aether-save-write-2.tmp"),
            "RenPy backup retains the slot, mirrors and signature inputs without transient files")
        zip.close()
    else:
        check(false, "Open the resolved RenPy archive")
    check(not FileAccess.file_exists(local.path_join("slot.save")) and FileAccess.get_file_as_bytes(legacy.path_join("slot.save")) == slot,
        "RenPy export leaves both banks unchanged")
    var marker := local.path_join(RenpyStorage.MIGRATION_MARKER)
    var local_archive := root.path_join("renpy-local.zip")
    put(marker, key)
    put(local.path_join(".aether-save-stage-4/slot.save"), slot)
    put(local.path_join(".aether-save-write-5.tmp"), key)
    export = Locations.resolve(game, "renpy", {}, user)
    check(export.main.path == local and Archive.export_zip("RenPy", "renpy", export, local_archive).get("error") == "no_saves",
        "A cleared RenPy bank remains authoritative without exporting its marker or staging files")
    DirAccess.remove_absolute(marker)
    put(local.path_join("persistent"), "current progress".to_utf8_buffer())
    export = Locations.resolve(game, "renpy", {}, user)
    check(export.main.path == local and Archive.export_zip("RenPy", "renpy", export, local_archive).get("count") == 1,
        "Existing local RenPy progress wins as a whole")

func check_nexas_banks(root: String) -> void:
    var game := root.path_join("nexas/first/title")
    var other := root.path_join("nexas/second/title")
    var user := root.path_join("nexas/user")
    DirAccess.make_dir_recursive_absolute(game)
    DirAccess.make_dir_recursive_absolute(other)
    var initial := Locations.resolve(game, "nexas", {}, user)
    if not ClassDB.class_has_method("AetherRuntimePlayer", "resolve_nexas_save_bank"):
        check(initial.main.get("error") == "save_location_unavailable", "Missing NeXAS locator cannot use a guessed directory")
        return
    var scoped := String(initial.main.path)
    var second := String(Locations.resolve(other, "nexas", {}, user).main.path)
    check(scoped != second and not DirAccess.dir_exists_absolute(user), "NeXAS previews separate copies without creating files")
    var flat := user.path_join("nexas")
    var owner := flat.path_join("LegacyOwner.txt")
    var slot := flat.path_join("save001.nxs")
    put(slot, "Godot legacy slot".to_utf8_buffer())
    check(Locations.resolve(game, "nexas", {}, user).main.get("error") == "ambiguous_save_location" and not FileAccess.file_exists(owner),
        "Unowned NeXAS slots cannot be claimed by preview")
    put(owner, (scoped.get_base_dir().get_file() + "\n").to_utf8_buffer())
    DirAccess.make_dir_recursive_absolute(flat.path_join("retail-protected/save001"))
    var banks := Locations.resolve(game, "nexas", {}, user)
    var archive := root.path_join("nexas-portable.zip")
    check(banks.main.path == flat and Archive.export_zip("NeXAS", "nexas", banks, archive).get("count") == 2,
        "Godot exports the selected legacy owner's slot and protection")
    var target := Locations.resolve(other, "nexas", {}, user, true)
    check(Archive.import_zip("NeXAS", "nexas", target, archive, root.path_join("nexas-backup.zip")).ok and
        FileAccess.get_file_as_string(second.path_join("save001.nxs")) == "Godot legacy slot" and
        DirAccess.dir_exists_absolute(second.path_join("retail-protected/save001")) and not FileAccess.file_exists(second.path_join("LegacyOwner.txt")), "NeXAS restores without copying application identity")
    var invalid := root.path_join("nexas-owner.zip")
    forged(invalid, "NeXAS", "main/LEGACYOWNER.TXT", "new owner".to_utf8_buffer(), "", "nexas")
    check(not Archive.import_zip("NeXAS", "nexas", banks, invalid, root.path_join("nexas-invalid-backup.zip")).ok and
        FileAccess.get_file_as_string(owner) == scoped.get_base_dir().get_file() + "\n", "NeXAS restore rejects case aliases for its owner")

func check_systemc_old_locations(root: String) -> void:
    var game := root.path_join("systemc-old-route")
    var local := game.path_join("savedata")
    var user := root.path_join("systemc-user")
    var legacy := SystemCOptions.user_directory(user, game).path_join("systemc")
    check(DirAccess.make_dir_absolute(game) == OK, "Create a SystemC location fixture")
    put(legacy.path_join("slot-1.json"), "old scoped slot".to_utf8_buffer())
    check(Locations.resolve(game, "systemc", {}, user, true).main.path == legacy,
        "SystemC restore keeps the old scoped fallback when the local bank is absent")
    var method_exists := ClassDB.class_has_method("AetherRuntimePlayer", "resolve_systemc_export_save_bank")
    if not method_exists:
        var legacy_export := Locations.resolve(game, "systemc", {}, user)
        var archive := root.path_join("systemc-legacy-no-binding.zip")
        check(legacy_export.main.path == legacy and Archive.export_zip("SystemC", "systemc", legacy_export, archive).get("count") == 1,
            "A host without the SystemC export method keeps the scoped legacy fallback")
    put(local.path_join("cache/retained"), "disposable cache".to_utf8_buffer())
    check(Locations.resolve(game, "systemc", {}, user, true).main.path == local,
        "An existing SystemC local bank retains the original restore target")
    if not method_exists:
        var local_export := Locations.resolve(game, "systemc", {}, user)
        var archive := root.path_join("systemc-local-no-binding.zip")
        check(local_export.main.path == local and Archive.export_zip("SystemC", "systemc", local_export, archive).get("error") == "no_saves",
            "A host without the SystemC export method retains the local metadata-only route")

func check_cmvs_export_bank(root: String) -> void:
    root = Locations._rfvp_resolve_path(root)
    var game := root.path_join("cmvs-game")
    var local := game.path_join("savedata")
    var user := root.path_join("cmvs-user")
    var scoped := user.path_join("cmvs")
    var legacy := scoped.path_join(Locations._hex64(Locations._fnv(game.to_utf8_buffer())))
    check(DirAccess.make_dir_absolute(game) == OK, "Create a CMVS game directory")
    var old := PackedByteArray([0, 1, 128, 255])
    var current := PackedByteArray([2, 3, 126, 254])
    put(legacy.path_join("system.dat"), old)
    put(legacy.path_join("save007.dat"), old)
    put(legacy.path_join(".cmvs-system.lock"), old)
    put(legacy.path_join(".cmvs-legacy-imported"), old)
    put(legacy.path_join("save007.dat.tmp"), old)
    put(legacy.path_join("unrelated/system.dat"), old)
    var archive := root.path_join("cmvs-old.zip")
    var export := Locations.resolve(game, "cmvs", {}, user)
    var restore := Locations.resolve(game, "cmvs", {}, user, true)
    check(restore.main.path == local and restore.main.files.is_empty(), "CMVS restore retains its original local target")
    if not ClassDB.class_has_method("AetherRuntimePlayer", "resolve_cmvs_export_save_bank"):
        check(export.main.path == local and Archive.export_zip("CMVS", "cmvs", export, archive).get("error") == "no_saves",
            "Without the new binding CMVS keeps the old local-only export route")
        return
    check(export.main.path == legacy and export.main.files.size() == 2, "CMVS selects only recognized files in its exact bank")
    check(Archive.export_zip("CMVS", "cmvs", export, archive).get("count") == 2, "Archive the scoped CMVS save files")
    var zip := ZIPReader.new()
    if zip.open(archive) == OK:
        var entries := Array(zip.get_files()).filter(func(entry: String) -> bool: return not entry.ends_with("/"))
        check(entries.size() == 3 and zip.read_file("main/system.dat") == old and zip.read_file("main/save007.dat") == old,
            "CMVS export preserves original bytes and omits locks, markers, temporary files and subdirectories")
        zip.close()
    else:
        check(false, "Open the scoped CMVS archive")
    if OS.get_name() != "Windows":
        var alias := root.path_join("cmvs-game-alias")
        check(fixture.create_link(game, alias) == OK, "Create a CMVS game root alias")
        var other := scoped.path_join(Locations._hex64(Locations._fnv(alias.to_utf8_buffer())))
        var decoy := other.path_join("system.dat")
        put(decoy, current)
        check(Locations.resolve(alias, "cmvs", {}, user).main.path == legacy,
            "A CMVS game root alias uses the provider's canonical identity")
        check(fixture.create_link(decoy, legacy.path_join("save999.dat")) == OK, "Create a linked CMVS slot")
        var linked := Locations.resolve(game, "cmvs", {}, user)
        check(Archive.export_zip("CMVS", "cmvs", linked, root.path_join("cmvs-link.zip")).get("error") == "unsafe_path",
            "A recognized linked CMVS slot cannot be exported")
        DirAccess.remove_absolute(legacy.path_join("save999.dat"))
        check(Locations.resolve(alias, "cmvs", {}, user, true).main.path == alias.path_join("savedata"),
            "CMVS restore preserves the original lexical local path")
    check(DirAccess.make_dir_absolute(local) == OK, "Create an empty local CMVS bank")
    var local_archive := root.path_join("cmvs-local.zip")
    var empty := Locations.resolve(game, "cmvs", {}, user)
    check(Archive.export_zip("CMVS", "cmvs", empty, local_archive).get("error") == "no_saves",
        "An empty local CMVS bank does not resurrect historical saves")
    put(local.path_join(".cmvs-legacy-imported"), current)
    var marker_only := Locations.resolve(game, "cmvs", {}, user)
    check(Archive.export_zip("CMVS", "cmvs", marker_only, local_archive).get("error") == "no_saves",
        "A local CMVS migration marker does not resurrect historical saves")
    put(local.path_join("system.dat"), current)
    var preferred := Locations.resolve(game, "cmvs", {}, user)
    check(preferred.main.path == local and Archive.export_zip("CMVS", "cmvs", preferred, local_archive).get("count") == 1,
        "A populated local CMVS bank takes precedence over the historical bank")
    check(FileAccess.get_file_as_bytes(legacy.path_join("system.dat")) == old,
        "CMVS export leaves the historical bank unchanged")

func check_ons_archive_sources(root: String) -> void:
    var primary := root.path_join("ons/savedata")
    var alternate := root.path_join("ons-historical")
    var envdata := "Current local settings".to_utf8_buffer()
    var slot := PackedByteArray([0, 128, 255])
    put(primary.path_join("envdata"), envdata)
    put(alternate.path_join("envdata"), "Older settings".to_utf8_buffer())
    put(alternate.path_join("save1.dat"), slot)
    put(alternate.path_join("unrelated.txt"), "Unrelated data".to_utf8_buffer())
    var banks := {"main": {"path": primary, "sources": {"envdata": alternate, "save1.dat": alternate}}}
    var archive := root.path_join("ons.zip")
    var result := Archive.export_zip("ONS", "onscripter", banks, archive)
    check(result.ok and result.count == 2, "ONS fills a missing slot from its selected alternate bank")
    var reader := ZIPReader.new()
    if reader.open(archive) == OK:
        check(reader.read_file("main/envdata") == envdata and reader.read_file("main/save1.dat") == slot
            and not reader.file_exists("main/unrelated.txt"), "ONS archive preserves the local file and includes only selected alternate bytes")
        reader.close()
    else:
        check(false, "Open the ONS archive with multiple sources")
    check(not FileAccess.file_exists(primary.path_join("save1.dat")) and FileAccess.get_file_as_bytes(alternate.path_join("save1.dat")) == slot,
        "ONS export leaves both save banks untouched")
    var absent := root.path_join("ons-new/savedata")
    var missing := {"main": {"path": absent, "sources": {"save1.dat": alternate}}}
    check(Archive.export_zip("ONS", "onscripter", missing, root.path_join("ons-missing.zip")).get("count") == 1
        and not DirAccess.dir_exists_absolute(absent), "ONS can read alternate saves without creating a missing primary bank")
    var rejected := root.path_join("ons-rejected.zip")
    var invalid := {"main": {"path": primary, "sources": {"../save1.dat": alternate}}}
    check(Archive.export_zip("ONS", "onscripter", invalid, rejected).get("error") == "unsafe_path",
        "An alternate source cannot supply an outside relative path")
    var failed := {"main": {"path": primary, "error": "read_failed"}}
    check(Archive.export_zip("ONS", "onscripter", failed, rejected).get("error") == "read_failed"
        and not FileAccess.file_exists(rejected), "A native bank error is reported before writing a ZIP")
    if OS.get_name() != "Windows":
        check(fixture.create_link(alternate.path_join("save1.dat"), alternate.path_join("save2.dat")) == OK,
            "Create an alternate save file symlink fixture")
        var linked := {"main": {"path": primary, "sources": {"save2.dat": alternate}}}
        check(Archive.export_zip("ONS", "onscripter", linked, rejected).get("error") == "unsafe_path",
            "Archive creation rejects a link in the selected alternate bank")

func check_artemis_export_bank(root: String) -> void:
    var game := root.path_join("artemis")
    var user := root.path_join("user")
    var local := game.path_join("SaveData")
    var generic := game.path_join("savedata")
    var ini := game.path_join("system.ini")
    put(game.path_join("system/first.iet"), "[stop]".to_utf8_buffer())
    put(ini, "[WINDOWS]\nBOOT=system/first.iet\n".to_utf8_buffer())
    check(Locations.resolve(game, "artemis", {}, user).main.path == generic,
        "An omitted Artemis save path keeps the previous export location")
    put(ini, "[WINDOWS]\nBOOT=system/first.iet\nSAVEPATH=./SaveData/\n".to_utf8_buffer())
    check(Locations.resolve(game, "artemis", {}, user, true).main.path == generic,
        "Godot Artemis restores still use the previous location")
    var export := Locations.resolve(game, "artemis", {}, user)
    if export.get("main", {}).get("path") == generic:
        return # The optional provider is absent from this Godot build.
    var actual := String(export.get("main", {}).get("path", ""))
    var real_game := Locations._rfvp_resolve_path(game)
    check(actual == local or actual == real_game.path_join("SaveData"),
        "Artemis export uses the configured case-preserved local folder")
    var old := user.path_join(".artemis-games").path_join(real_game.sha1_text().left(20)).path_join("SaveData")
    put(old.path_join("slot.dat"), "Scoped Artemis slot".to_utf8_buffer())
    check(Locations.resolve(game, "artemis", {}, user).main.path == old,
        "Artemis export selects the matching scoped bank when no local save exists")
    put(local.path_join("slot.dat"), "Current Artemis slot".to_utf8_buffer())
    check(Locations.resolve(game, "artemis", {}, user).main.path == actual,
        "A populated local Artemis bank supersedes its scoped legacy bank")
    put(ini, "[WINDOWS]\nBOOT=system/first.iet\nSAVEPATH=../OtherTitle\n".to_utf8_buffer())
    check(Locations.resolve(game, "artemis", {}, user).is_empty(), "An unsafe Artemis path prevents export without guessing a bank")

func _initialize() -> void:
    fixture = DirAccess.create_temp("aether-save-test")
    var root := fixture.get_current_dir()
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
    check_softpal_precedence(root)
    check_softpal_archive_names(root)
    check_tyrano_committed_archive(root)
    check_tyrano_initialized_restore(root)
    check_advhd_local_archive(root)
    check_catsystem2_export_bank(root)
    check_bgi_export_bank(root)
    check_yuris_export_bank(root)
    check_renpy_export_bank(root)
    check_systemc_old_locations(root)
    check_nexas_banks(root)
    check_cmvs_export_bank(root)
    check_ons_archive_sources(root)
    check_artemis_export_bank(root)
    print("Save archive failures: %d" % failures)
    quit(0 if failures == 0 else 1)
