extends RefCounted
## Only read short literal version declarations. Never import game-supplied Python.
const Config = preload("res://scripts/game_render_config.gd")
const VERSIONS := {"8": "8.6.2", "7": "7.8.7", "6": "6.99.14.3"}
const CHOICES := ["auto", "8", "7", "6"]

static func preference(root: String) -> String:
    var value = Config.read(root).document.get("renpy_version", "auto")
    return value if value in CHOICES else "auto"

static func save(root: String, choice: String) -> Error:
    if choice not in CHOICES or root.is_empty():
        return ERR_INVALID_PARAMETER
    var config := Config.read(root)
    if config.error != OK:
        return config.error
    if choice == "auto":
        config.document.erase("renpy_version")
    else:
        config.document.renpy_version = choice
    return Config.write_document(config.path, config.document)

static func _declaration(directory: String, name: String, pattern: String) -> String:
    var parent := DirAccess.open(directory)
    if parent == null or parent.is_link(name):
        return ""
    var file := FileAccess.open(directory.path_join(name), FileAccess.READ)
    if file == null:
        return ""
    var text := file.get_buffer(mini(file.get_length(), 16384)).get_string_from_utf8()
    var found := RegEx.create_from_string(pattern).search(text)
    return found.get_string(1) if found else ""

static func select(root: String, relative: String) -> String:
    var choice := preference(root)
    if choice != "auto":
        return choice
    var game := root.path_join(relative).simplify_path()
    var declared := _declaration(game, "script_version.txt", r"^\s*\(\s*([678])\s*,\s*\d+")
    if not declared.is_empty():
        return declared
    # A directly imported game/ is the boundary of the library entry.
    var base := root if relative == "." else game.get_base_dir()
    var parent := DirAccess.open(base)
    if parent == null:
        return "8"
    if not parent.is_link("renpy"):
        var engine := base.path_join("renpy")
        declared = _declaration(engine, "vc_version.py", "(?m)^version[ \\t]*=[ \\t]*u?['\"]([678])\\.\\d+")
        if declared.is_empty():
            declared = _declaration(engine, "__init__.py", r"(?m)^version_tuple[ \t]*=[ \t]*\(\s*([678])\s*,\s*\d+")
        if not declared.is_empty():
            return declared
    if not parent.is_link("lib"):
        var lib := base.path_join("lib")
        if DirAccess.dir_exists_absolute(lib.path_join("pythonlib2.7")):
            return "6"
        if DirAccess.dir_exists_absolute(lib.path_join("python2.7")):
            return "7"
    return "8"
