extends RefCounted
## Per-game text settings, shared by the detail editor and native startup.
const Config = preload("res://scripts/game_render_config.gd")
const ENGINES := ["onscripter", "yuris", "systemc", "kaguya", "majiro", "rfvp", "bgi", "advhd", "escude", "softpal", "catsystem2", "entisgls"]
const LEGACY_ENCODING_ENGINES := ["systemc", "yuris", "rfvp"]
const BYTE_ENCODINGS := ["CP932", "GBK", "GB18030", "BIG5", "CP949", "UTF-8"]
const FONT_LIMIT := 32 * 1024 * 1024
const FONT_DIRECTORY := "aether_fonts"
const IOS_CONTAINER_PATH := "/var/mobile/Containers/Data/Application/"

static func encodings(runtime: String) -> Array:
    if runtime == "entisgls" or runtime not in ENGINES:
        return [""]
    if runtime in ["onscripter", "rfvp"]:
        return ["", "CP932", "GBK", "BIG5", "CP949", "UTF-8"]
    return [""] + BYTE_ENCODINGS

static func legacy_encoding(game: Dictionary, runtime: String) -> String:
    var value := ""
    match runtime:
        "yuris": value = String(game.get("yurisScriptEncoding", ""))
        "systemc": value = String(game.get("systemcScriptEncoding", ""))
        "rfvp": value = String(game.get("rfvpEncoding", ""))
    match value.to_upper():
        "SJIS", "SHIFT-JIS", "CP932": return "CP932"
        "UTF8", "UTF-8": return "UTF-8"
        "GBK", "CP936": return "GBK"
        "GB18030": return "GB18030"
        "BIG5", "BIG-5", "CP950": return "BIG5"
        "CP949", "UHC", "WINDOWS-949": return "CP949"
    return ""

static func valid_font_path(relative: String) -> bool:
    if relative.is_empty():
        return true
    if relative.is_absolute_path() or ":" in relative or "\\" in relative or relative.to_utf8_buffer().has(0):
        return false
    if ".." in relative.split("/"):
        return false
    return relative.get_extension().to_lower() in ["ttf", "otf"]

static func read(root: String, runtime: String, game: Dictionary = {}) -> Dictionary:
    var loaded := Config.read(root)
    loaded["text"] = {"encoding": legacy_encoding(game, runtime), "font_file": ""}
    if loaded.error != OK:
        return loaded
    var raw = loaded.document.get("text", {})
    if not raw is Dictionary:
        loaded.error = ERR_PARSE_ERROR
        return loaded
    if runtime in LEGACY_ENCODING_ENGINES and not raw.has("encoding"):
        var fallback = raw.get("legacy_encoding")
        if fallback is String and not fallback.is_empty() and fallback in encodings(runtime):
            loaded.text.encoding = fallback
    for key in ["encoding", "font_file"]:
        if raw.has(key):
            if not raw[key] is String:
                loaded.error = ERR_PARSE_ERROR
                return loaded
            loaded.text[key] = raw[key]
    if loaded.text.encoding not in encodings(runtime) or not valid_font_path(loaded.text.font_file):
        loaded.error = ERR_INVALID_DATA
    return loaded

static func legacy_export_document(loaded: Dictionary, game: Dictionary, runtime: String) -> Dictionary:
    if runtime not in LEGACY_ENCODING_ENGINES or loaded.error != OK or String(loaded.path).is_empty():
        return {}
    var directory := DirAccess.open(String(loaded.path).get_base_dir())
    if directory == null or directory.is_link(Config.FILE_NAME) or directory.dir_exists(Config.FILE_NAME):
        return {}
    var settings: Dictionary = loaded.document.get("text", {})
    if settings.has("encoding"):
        return {}
    var value = settings.get("legacy_encoding", legacy_encoding(game, runtime))
    if not value is String or value.is_empty() or value not in encodings(runtime):
        return {}
    return {"format": "aether.game-text", "version": 1, "runtime": runtime, "text": {"legacy_encoding": value}}

static func _ios_managed_relative(previous: String) -> String:
    var path := previous.trim_prefix("/private")
    if not path.begins_with(IOS_CONTAINER_PATH) or path.simplify_path() != path:
        return ""
    var parts := path.trim_prefix(IOS_CONTAINER_PATH).split("/")
    if parts.size() < 4 or parts[1] != "Documents" or parts[2] != "Games":
        return ""
    var uuid := parts[0].split("-")
    var lengths := [8, 4, 4, 4, 12]
    if uuid.size() != lengths.size():
        return ""
    for index in lengths.size():
        if uuid[index].length() != lengths[index] or not uuid[index].is_valid_hex_number() or uuid[index].begins_with("+"):
            return ""
    return "/".join(parts.slice(3))

static func _is_exact_legacy_root(root: String, game: Dictionary, managed_library: String) -> bool:
    if root == managed_library:
        return false
    # Godot records prior paths when it rehomes a card, including basename guesses.
    var history = game.get("cacheLegacyRoots", [])
    if not history is Array and not history is PackedStringArray:
        return false
    var relative := ""
    if not managed_library.is_empty() and root.begins_with(managed_library + "/"):
        var container := DirAccess.open(managed_library.get_base_dir())
        if container == null or container.is_link(managed_library.get_file()):
            return false
        relative = root.trim_prefix(managed_library + "/")
        var parent := managed_library
        for part in relative.split("/"):
            var directory := DirAccess.open(parent)
            if directory == null or directory.is_link(part):
                return false
            parent = parent.path_join(part)
    for previous in history:
        if not previous is String or (previous != root and (relative.is_empty() or _ios_managed_relative(previous) != relative)):
            return false
    return true

static func reconcile_legacy_settings(games: Array[Dictionary], managed_library: String = "") -> void:
    var by_root := {}
    for game in games:
        var path = game.get("path")
        if not path is String or not path.is_absolute_path() or path.contains("://") or path.simplify_path() != path:
            continue
        var root: String = path.get_base_dir() if FileAccess.file_exists(path) else path.trim_suffix("/")
        if not root.is_absolute_path() or root.get_file().is_empty():
            continue
        if by_root.has(root):
            # One config affects every card rooted here. Keep per-card choices if the root is shared.
            by_root[root] = {}
        else:
            by_root[root] = game
    for root: String in by_root:
        var game: Dictionary = by_root[root]
        var runtime = game.get("engine")
        if not runtime is String or runtime not in LEGACY_ENCODING_ENGINES:
            continue
        var encoding := legacy_encoding(game, runtime)
        if encoding.is_empty() or encoding not in encodings(runtime) or not _is_exact_legacy_root(root, game, managed_library):
            continue
        var parent := DirAccess.open(root.get_base_dir())
        var directory := DirAccess.open(root)
        if parent == null or directory == null or parent.is_link(root.get_file()) or \
                directory.is_link(Config.FILE_NAME) or directory.dir_exists(Config.FILE_NAME):
            continue
        var path: String = game.path
        if path != root and directory.is_link(path.get_file()):
            continue
        var loaded := read(root, runtime)
        if loaded.error != OK:
            continue
        var text: Dictionary = loaded.document.get("text", {})
        if text.has("encoding") or text.has("legacy_encoding"):
            continue
        if directory.file_exists(Config.FILE_NAME):
            var file := FileAccess.open(loaded.path, FileAccess.READ_WRITE)
            if file == null:
                continue
            file.close()
        text["legacy_encoding"] = encoding
        loaded.document["text"] = text
        Config.write_document(loaded.path, loaded.document, true)

static func font_path(root: String, relative: String) -> String:
    if relative.is_empty() or not valid_font_path(relative):
        return ""
    var parent := root
    for part in relative.split("/", false):
        var directory := DirAccess.open(parent)
        if directory == null or directory.is_link(part):
            return ""
        parent = parent.path_join(part)
    return parent if FileAccess.file_exists(parent) else ""

static func load_font(path: String) -> Dictionary:
    var result := {"error": ERR_FILE_UNRECOGNIZED, "font": null, "data": PackedByteArray(), "extension": path.get_extension().to_lower(), "name": path.get_file()}
    if result.extension not in ["ttf", "otf"]:
        return result
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null:
        result.error = FileAccess.get_open_error()
        return result
    if file.get_length() < 12 or file.get_length() > FONT_LIMIT:
        return result
    if file.get_buffer(4).hex_encode() not in ["00010000", "4f54544f", "74727565"]:
        return result
    var font := FontFile.new()
    var error := font.load_dynamic_font(path)
    if error != OK or font.get_supported_chars().is_empty():
        return result
    result.error = OK
    result.font = font
    result.data = font.data
    return result

static func save(root: String, runtime: String, game: Dictionary, patch: Dictionary, imported: Dictionary = {}) -> Error:
    if runtime not in ENGINES or not DirAccess.dir_exists_absolute(root):
        return ERR_INVALID_PARAMETER
    var loaded := read(root, runtime, game)
    if loaded.error != OK:
        return loaded.error
    var text_settings: Dictionary = loaded.document.get("text", {}).duplicate(true)
    for key in ["encoding", "font_file"]:
        if not text_settings.has(key) and (key != "encoding" or not text_settings.has("legacy_encoding")):
            text_settings[key] = loaded.text[key]
    for key in patch:
        if key not in ["encoding", "font_file"] or not patch[key] is String:
            return ERR_INVALID_PARAMETER
        text_settings[key] = patch[key]
    if text_settings.get("encoding", loaded.text.encoding) not in encodings(runtime) or not valid_font_path(text_settings.font_file):
        return ERR_INVALID_PARAMETER
    var created := ""
    if not imported.is_empty():
        if not patch.has("font_file") or imported.get("error", FAILED) != OK or not imported.get("data") is PackedByteArray:
            return ERR_INVALID_DATA
        var bytes: PackedByteArray = imported.data
        if bytes.is_empty() or bytes.size() > FONT_LIMIT or imported.get("extension", "") not in ["ttf", "otf"]:
            return ERR_INVALID_DATA
        var hash := HashingContext.new()
        hash.start(HashingContext.HASH_SHA256)
        hash.update(bytes)
        var name := String(imported.get("name", ""))
        if name.is_empty() or "/" in name or not valid_font_path(name):
            return ERR_INVALID_DATA
        # Keep the original filename readable; the content hash separates
        # different fonts with the same name and makes repeated imports stable.
        var subdirectory := FONT_DIRECTORY.path_join(hash.finish().hex_encode())
        var relative := subdirectory.path_join(name)
        var directory := DirAccess.open(root)
        if directory.is_link(FONT_DIRECTORY):
            return ERR_FILE_BAD_PATH
        if DirAccess.dir_exists_absolute(root.path_join(FONT_DIRECTORY)) and DirAccess.open(root.path_join(FONT_DIRECTORY)).is_link(subdirectory.get_file()):
            return ERR_FILE_BAD_PATH
        var error := DirAccess.make_dir_recursive_absolute(root.path_join(subdirectory))
        if error != OK:
            return error
        var destination := root.path_join(relative)
        if DirAccess.open(root.path_join(subdirectory)).is_link(name):
            return ERR_FILE_BAD_PATH
        if FileAccess.file_exists(destination):
            if font_path(root, relative).is_empty() or FileAccess.get_file_as_bytes(destination) != bytes:
                return ERR_FILE_CORRUPT
        else:
            var file := FileAccess.open(destination, FileAccess.WRITE)
            if file == null:
                return FileAccess.get_open_error()
            file.store_buffer(bytes)
            file.flush()
            error = file.get_error()
            file.close()
            if error != OK:
                DirAccess.remove_absolute(destination)
                return error
            created = destination
        text_settings.font_file = relative
    elif not text_settings.font_file.is_empty() and font_path(root, text_settings.font_file).is_empty():
        return ERR_FILE_NOT_FOUND
    loaded.document["text"] = text_settings
    var saved := Config.write_document(loaded.path, loaded.document)
    if saved != OK and not created.is_empty():
        DirAccess.remove_absolute(created)
    return saved
