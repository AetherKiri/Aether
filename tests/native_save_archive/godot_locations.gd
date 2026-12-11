extends SceneTree

const Locations := preload("res://scripts/game_save_locations.gd")

func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    if args.size() != 1:
        quit(2)
        return
    var fixture := args[0]
    var matches := []
    for case: Dictionary in JSON.parse_string(FileAccess.get_file_as_string(fixture.path_join("cases.json"))):
        var root := fixture.path_join(case.directory)
        var base := fixture.path_join("user")
        var game := {"launchFile": case.get("launch_file", "")}
        var export_banks := Locations.resolve(root, case.runtime, game, base, false)
        var restore_banks := Locations.resolve(root, case.runtime, game, base, true)
        matches.append({"export": export_banks, "restore": restore_banks})
    var report := FileAccess.open(fixture.path_join("godot.json"), FileAccess.WRITE)
    report.store_string(JSON.stringify(matches))
    report.close()
    quit()
