extends RefCounted

# A suspended Unity player still owns its scripting domain. Hand off the
# user's selection to the next process without persisting an executable path.
const MAX_AGE_SECONDS := 600
const UnityGame = preload("res://scripts/unity_game.gd")


static func request_path() -> String:
    if OS.get_name() != "iOS" or not ClassDB.class_exists("AetherUnityPlayer") \
            or not ClassDB.class_has_method("AetherUnityPlayer", "switch_request_path"):
        return ""
    return ClassDB.class_call_static("AetherUnityPlayer", "switch_request_path")


static func _identity(path: String, home: String) -> String:
    # iOS can move the app container on update. Keep the entire relative path
    # so equally named folders in different library entries stay distinct.
    var prefix := home.trim_suffix("/") + "/"
    var normalized := path.simplify_path()
    if normalized.begins_with(prefix):
        normalized = "user://" + normalized.trim_prefix(prefix)
    return normalized.sha256_text()


static func _content_id(data: String, home: String) -> String:
    var managers := data.path_join("globalgamemanagers")
    if not FileAccess.file_exists(managers):
        managers = data.path_join("data.unity3d")
    var backend := UnityGame.backend(data)
    if not FileAccess.file_exists(managers) or backend not in ["Mono", "IL2CPP"]:
        return ""
    var identity := "%s/%s/%d" % [_identity(data, home), UnityGame.version(data),
        FileAccess.get_modified_time(managers)]
    # Preserve existing Mono requests. An IL2CPP import also depends on its
    # metadata, which can change independently of a packed data.unity3d.
    if backend == "IL2CPP":
        var metadata := data.path_join("il2cpp_data/Metadata/global-metadata.dat")
        identity += "/IL2CPP/%d" % FileAccess.get_modified_time(metadata)
    return identity.sha256_text()


static func queue(file: String, home: String, game: Dictionary, data: String) -> Error:
    var path := String(game.get("path", ""))
    var content := _content_id(data, home)
    if file.is_empty() or path.is_empty() or content.is_empty():
        return ERR_INVALID_PARAMETER
    var out := FileAccess.open(file, FileAccess.WRITE)
    if out == null:
        return FileAccess.get_open_error()
    out.store_string(_identity(path, home) + content)
    out.flush()
    var error := out.get_error()
    out.close()
    if error != OK:
        cancel(file)
    return error


static func cancel(file: String) -> void:
    if not file.is_empty() and FileAccess.file_exists(file):
        DirAccess.remove_absolute(file)


static func take(file: String, home: String, games: Array, resolve: Callable) -> Dictionary:
    if file.is_empty() or not FileAccess.file_exists(file):
        return {}
    var age := int(Time.get_unix_time_from_system()) - FileAccess.get_modified_time(file)
    var request := FileAccess.open(file, FileAccess.READ)
    var token := request.get_as_text() if request != null and request.get_length() == 128 else ""
    if request != null:
        request.close()
    # Consume before resolving or starting. A failed launch must never loop.
    if DirAccess.remove_absolute(file) != OK or age < 0 or age > MAX_AGE_SECONDS or token.is_empty():
        return {}
    for game in games:
        var path := String(game.get("path", ""))
        if path.is_empty() or _identity(path, home) != token.left(64):
            continue
        var route: Dictionary = resolve.call(game)
        if route.get("player") != "unity" or route.get("host") == "unavailable" or not route.get("entry"):
            return {}
        var data := ProjectSettings.globalize_path(String(route.root).path_join(route.entry).simplify_path())
        if _content_id(data, home) == token.right(64):
            return game.duplicate(true)
    return {}
