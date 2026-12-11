extends SceneTree

const Archive := preload("res://scripts/game_save_archive.gd")

func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    if args.size() != 2:
        quit(2)
        return
    var names: Array = JSON.parse_string(FileAccess.get_file_as_string(args[0]))
    var output := FileAccess.open(args[1], FileAccess.WRITE)
    output.store_string(JSON.stringify(names.map(Archive.folder_name)))
    output.close()
    quit(0)
