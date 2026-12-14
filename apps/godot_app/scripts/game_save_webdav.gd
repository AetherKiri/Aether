extends RefCounted

const Archive := preload("res://scripts/game_save_archive.gd")
const Locations := preload("res://scripts/game_save_locations.gd")

static func valid_config(config: Dictionary) -> bool:
    var server := String(config.get("server", ""))
    var directory := String(config.get("directory", ""))
    var username := String(config.get("username", ""))
    var authority := server.trim_prefix("https://").get_slice("/", 0)
    if not server.begins_with("https://") or authority.is_empty() or authority.contains("@"):
        return false
    for character in ["?", "#", "\\", " ", "\r", "\n", "\t"]:
        if server.contains(character):
            return false
    if not directory.is_empty() and not Archive.safe_relative(directory):
        return false
    return not username.strip_edges().is_empty() and not username.contains(":") and \
        (not String(config.get("password", "")).is_empty() or config.get("has_password", false) == true)

static func game_name(game: Dictionary) -> String:
    # Use the library entry, not a nested runtime root such as "game-files".
    var path := String(game.get("path", "")).replace("\\", "/").trim_suffix("/")
    var name := path.get_file()
    if game.get("archiveFileEntry", false) or FileAccess.file_exists(path):
        # Different games often have an identically named data.xp3 entry.
        name = path.get_base_dir().get_file().path_join(name)
    return Archive.identity(name)

static func key(name: String, engine: String) -> String:
    return JSON.stringify([engine, name]).sha256_text()

static func test(request: RefCounted) -> Dictionary:
    var error: String = request.transfer("test", "", "")
    return {"ok": error.is_empty(), "error": error}

static func upload(request: RefCounted, name: String, engine: String, banks: Dictionary, path: String) -> Dictionary:
    var packed := Archive.export_zip(name, engine, banks, path)
    if not packed.ok:
        return packed
    var verified := Archive.validate_zip(name, engine, banks, path)
    if not verified.ok:
        return verified
    var error: String = request.transfer("upload", key(name, engine), path)
    return {"ok": error.is_empty(), "error": error, "created_at": verified.created_at}

static func download(request: RefCounted, name: String, engine: String, banks: Dictionary, path: String,
        backup: String, root: String, game: Dictionary) -> Dictionary:
    var error: String = request.transfer("download", key(name, engine), path)
    if not error.is_empty():
        return {"ok": false, "error": error}
    return Archive.import_zip(name, engine, banks, path, backup,
        Locations.prepare_import.bind(root, engine, game, OS.get_user_data_dir()))
