extends SceneTree

const Archive := preload("res://scripts/game_save_archive.gd")

func _initialize() -> void:
    var args := OS.get_cmdline_user_args()
    if args.size() != 3:
        quit(2)
        return
    var root := args[0]
    var native_export := args[1]
    var godot_export := args[2]
    var banks := {"main": {"path": root, "exclude": ["cache", "font-faces"]}}
    if not Archive._bounded_zip(native_export):
        printerr("Godot rejected the native ZIP directory")
        quit(1)
        return
    var zip := ZIPReader.new()
    if zip.open(native_export) != OK or zip.read_file("main/中文/缩略图.bin") != "thumbnail".to_utf8_buffer():
        printerr("Godot could not read the Unicode path from the native archive")
        quit(1)
        return
    zip.close()
    var imported := Archive.import_zip("游戏甲", "catsystem2", banks, native_export, godot_export + ".before.zip")
    if not imported.ok or imported.count != 2:
        printerr("Godot could not restore the native archive: " + str(imported))
        quit(1)
        return
    var exported := Archive.export_zip("游戏甲", "catsystem2", banks, godot_export)
    if not exported.ok or exported.count != 2:
        printerr("Godot could not export the verification fixture: " + str(exported))
        quit(1)
        return
    print("Godot restored the native archive and exported a compatible backup")
    quit()
