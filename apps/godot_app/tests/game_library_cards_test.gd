extends SceneTree

const Cards := preload("res://scripts/game_library_cards.gd")

var failures := 0

func expect(condition: bool, message: String) -> void:
    if not condition:
        failures += 1
        push_error(message)

func write(path: String, text: String) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    file.store_string(text)
    file.close()

func check_direct_files(root: String) -> void:
    var inputs: Array[Dictionary] = []
    var files := ["Main.exe", "Story 🎮.HCB", "Standalone.XP3"]
    for filename: String in files:
        var path := root.path_join(filename)
        write(path, "Direct file")
        inputs.append({"path": path, "title": filename, "launchFile": "Ignored.hcb",
            "type": "Archive" if filename.ends_with(".XP3") else "Directory"})

    var directory := root.path_join("Folder.xp3")
    expect(DirAccess.make_dir_absolute(directory) == OK, "Create a directory named like a launch file")
    var missing := root.path_join("Missing.xp3")
    inputs.append_array([
        {"path": missing, "title": "Moved marked file", "archiveFileEntry": true, "launchFile": "Ignored.hcb"},
        {"path": directory, "title": "Present folder", "type": "Archive", "launchFile": "Folder.exe"},
        {"path": directory, "title": "Present folder with stale marker", "archiveFileEntry": true, "launchFile": "Folder.exe"},
        {"path": missing + "/", "title": "Slash-terminated folder", "archiveFileEntry": true, "launchFile": "Folder.exe"},
        {"path": missing, "title": "Unavailable ambiguous path", "type": "Archive", "launchFile": "Folder.exe"},
        {"path": missing, "title": "Invalid marker", "archiveFileEntry": "true", "launchFile": "Folder.exe"},
        {"path": root.path_join("old.bin"), "title": "Unsupported direct entry", "archiveFileEntry": true, "launchFile": "Ignored.hcb"},
        {"path": root.path_join("C:old.exe"), "title": "Unsafe direct name", "archiveFileEntry": true, "launchFile": "Ignored.hcb"},
        {"path": "content://com.example/private/secret.xp3", "title": "Opaque source", "archiveFileEntry": true},
    ])
    var cards: Array = Cards.document(inputs).games
    for index in range(files.size()):
        expect(cards[index].get("directFile") == files[index] and not cards[index].has("launchFile"),
            "Use only the filename for an observed direct file: " + files[index])
    expect(cards[3].get("directFile") == "Missing.xp3" and not cards[3].has("launchFile"),
        "A stored archive file marker preserves a moved direct file")
    for index in range(4, 9):
        expect(not cards[index].has("directFile") and cards[index].get("launchFile") == "Folder.exe",
            "Keep the startup choice for a directory or an ambiguous path: " + cards[index].title)
    for index in range(9, 12):
        expect(not cards[index].has("directFile") and not cards[index].has("launchFile") and cards[index].get("invalidLaunchFile") == true,
            "Mark a known direct entry whose filename cannot be exported: " + cards[index].title)
    expect(not cards[11].has("locationName") and not JSON.stringify(cards).contains(root),
        "No source address is exported with the direct filenames")
    for filename: String in ["Saga.AIN", "Script.A"]:
        var present := root.path_join(filename)
        write(present, "Archived project member")
        var missing_path := root.path_join("Unavailable").path_join(filename)
        var extra_cards: Array = Cards.document([
            {"path": present, "title": "Observed file"},
            {"path": missing_path, "title": "Moved marked file", "archiveFileEntry": true, "launchFile": "Ignored.hcb"},
            {"path": missing_path, "title": "Unavailable ambiguous path", "launchFile": "Folder.exe"},
        ]).games
        for index in [0, 1]:
            expect(extra_cards[index].get("directFile") == filename and not extra_cards[index].has("launchFile"),
                "Direct archive identity keeps the basename and suppresses the manual choice: " + filename)
        expect(not extra_cards[2].has("directFile") and extra_cards[2].get("launchFile") == "Folder.exe",
            "Unavailable archive extension alone cannot identify a direct file: " + filename)

func _initialize() -> void:
    var fixture := DirAccess.create_temp("aether-library-cards")
    var normal := fixture.get_current_dir().path_join("本編🎮")
    var script := normal.path_join("脚本/次の章.HCB")
    expect(DirAccess.make_dir_recursive_absolute(script.get_base_dir()) == OK, "Create an isolated game folder")
    write(script, "Selected startup script")
    var outside := fixture.get_current_dir().path_join("outside.hcb")
    write(outside, "Unrelated script")

    var originals := [
        {"path": normal + "/", "title": "原作の名前 🎮", "name": "Original", "lastPlayed": 1710111111.0,
            "playDurationSeconds": 10981, "launchFile": "./脚本\\次の章.HCB", "engine": "rfvp",
            "bookmark": "opaque", "savedata": "private", "rfvpEncoding": "GBK", "cacheLegacyRoots": ["/old"]},
        {"path": normal, "name": "別のタイトル", "launchFile": ""},
        {"path": normal, "title": "Old card with no choice", "lastPlayed": "1710111111"},
        {"path": normal, "title": "Invalid entry", "launchFile": "../outside.hcb"},
        {"path": normal, "title": "Absolute entry", "launchFile": script},
        {"path": normal, "title": "Drive-relative entry", "launchFile": "C:script.hcb"},
        {"path": normal, "title": "Missing entry", "launchFile": "脚本/missing.hcb"},
        {"path": normal, "title": "Unrecognized entry", "launchFile": "scripts/source.txt"},
        {"path": "content://some.provider/private%2Ftitle", "title": "Granted media"},
        {"path": normal, "title": "/An explicit display title/", "name": "Other name"},
        {"path": "user://Games/Managed Game/", "title": "🎮".repeat(257), "name": "Fallback title"},
    ]
    if OS.get_name() in ["macOS", "Linux"]:
        expect(fixture.create_link(outside, normal.path_join("linked.hcb")) == OK, "Create a linked startup file")
        originals.append({"path": normal, "title": "Linked entry", "launchFile": "linked.hcb"})

    var snapshot := originals.duplicate(true)
    var document := Cards.document(originals)
    var exported: Array = document.games
    expect(document.keys().size() == 3 and document.format == "aether.godot-games" and document.version == 1,
        "Export the versioned envelope")
    expect(exported[0] == {"title": "原作の名前 🎮", "locationName": "本編🎮", "launchFile": "脚本/次の章.HCB",
        "lastPlayed": 1710111111, "playDurationSeconds": 10981}, "Preserve title, aggregate seconds and normalized relative selection")
    expect(exported[1].title == "別のタイトル" and exported[1].has("launchFile") and exported[1].launchFile.is_empty(),
        "Name fallback and explicit automatic choice survive export")
    expect(not exported[2].has("launchFile") and not exported[2].has("invalidLaunchFile") and exported[2].lastPlayed == 0,
        "An absent choice and malformed history stay separate")
    for index: int in [3, 4, 5, 7]:
        expect(not exported[index].has("launchFile") and exported[index].get("invalidLaunchFile") == true,
            "Flag unsafe entry without exporting its path: " + exported[index].title)
    expect(exported[6].launchFile == "脚本/missing.hcb", "Retain a missing file's safe relative path for the receiving validator")
    if OS.get_name() in ["macOS", "Linux"]:
        expect(exported[-1].launchFile == "linked.hcb", "A relative link is also a hint for the receiving validator")
    expect(not exported[8].has("locationName"), "An opaque URI does not expose a location hint")
    expect(exported[9].title == "/An explicit display title/", "The user title survives even if it looks like a path")
    expect(exported[10].title == "Fallback title" and exported[10].locationName == "Managed Game",
        "Apply the title byte limit and use only the user URI's leaf as a display hint")
    expect(originals == snapshot, "The library records stay unchanged")
    expect(FileAccess.get_file_as_string(script) == "Selected startup script" and FileAccess.get_file_as_string(outside) == "Unrelated script",
        "Export leaves source files intact")
    var catalog := fixture.get_current_dir().path_join("aetherkiri_games.json")
    var moved := fixture.get_current_dir().path_join("Unavailable old location")
    var catalog_json := JSON.stringify([{"path": moved, "title": "Moved game", "launchFile": "chapter.hcb",
        "lastPlayed": 1710111111, "playDurationSeconds": 10981}])
    write(catalog, catalog_json)
    var moved_cards: Array = Cards.document(Cards.read_catalog(catalog)).games
    expect(not DirAccess.dir_exists_absolute(moved) and moved_cards == [{"title": "Moved game",
        "locationName": "Unavailable old location", "launchFile": "chapter.hcb", "lastPlayed": 1710111111,
        "playDurationSeconds": 10981}], "Export retains stored cards from unavailable game roots")
    expect(FileAccess.get_file_as_string(catalog) == catalog_json, "Export leaves the original catalog intact")
    expect(Cards.document([{"path": ""}, "bad record"]).games.is_empty(), "Skip empty and malformed cards")
    check_direct_files(fixture.get_current_dir())
    print("Game library card export failures: %d" % failures)
    quit(1 if failures else 0)
