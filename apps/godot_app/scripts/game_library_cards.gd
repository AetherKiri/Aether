extends RefCounted

const LaunchEntry := preload("res://scripts/game_launch_entry.gd")
const FILE_NAME := "Aether Game Library.json"
const MAXIMUM_BYTES := 1024 * 1024
const MAXIMUM_TITLE_BYTES := 1024
const MAXIMUM_PATH_BYTES := 4096
const LATEST_UNIX_SECONDS := 253402300799
const MAXIMUM_PLAY_SECONDS := 31557600000

static func read_catalog(path: String) -> Array:
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null:
        return []
    var parsed = JSON.parse_string(file.get_as_text())
    return parsed if parsed is Array else []

static func document(games: Array) -> Dictionary:
    var cards: Array[Dictionary] = []
    for game in games:
        if not game is Dictionary:
            continue
        var path = game.get("path")
        var location := _location_name(path)
        var title := _title(game.get("title"))
        if title.is_empty():
            title = _title(game.get("name"))
        if title.is_empty():
            title = _title(location)
        if title.is_empty():
            continue
        var card := {
            "title": title,
            "lastPlayed": _seconds(game.get("lastPlayed"), LATEST_UNIX_SECONDS),
            "playDurationSeconds": _seconds(game.get("playDurationSeconds"), MAXIMUM_PLAY_SECONDS),
        }
        if not location.is_empty():
            card["locationName"] = location
        if _is_direct_file(game, path, location):
            if location.rfind(".") > 0 and _is_supported_direct_file(location) and \
                    not (location.length() >= 2 and location[1] == ":"):
                card["directFile"] = location
            else:
                card["invalidLaunchFile"] = true
        elif game.has(LaunchEntry.FIELD):
            var launch_file = _launch_file(game)
            if launch_file is String:
                card["launchFile"] = launch_file
            else:
                card["invalidLaunchFile"] = true
        cards.append(card)
    return {"format": "aether.godot-games", "version": 1, "games": cards}

static func _title(value) -> String:
    if not value is String or value.is_empty():
        return ""
    var bytes: PackedByteArray = value.to_utf8_buffer()
    return value if bytes.size() <= MAXIMUM_TITLE_BYTES and not bytes.has(0) else ""

static func _location_name(path) -> String:
    if not path is String:
        return ""
    if path.begins_with("user://"):
        path = path.trim_prefix("user://")
    elif path.contains("://"):
        return ""
    var name: String = path.replace("\\", "/").rstrip("/").get_file()
    var bytes := name.to_utf8_buffer()
    return name if not name in [".", ".."] and bytes.size() <= MAXIMUM_PATH_BYTES and not bytes.has(0) else ""

static func _is_supported_direct_file(filename: String) -> bool:
    # The archive planner can use these files to identify a card in a shared
    # directory. The runtime still discovers its own entry from that directory.
    return LaunchEntry.is_supported_file(filename) or filename.get_extension().to_lower() in ["ain", "a"]

static func _is_direct_file(game: Dictionary, path, location: String) -> bool:
    var archive_entry = game.get("archiveFileEntry")
    var marked: bool = archive_entry is bool and archive_entry
    if not path is String or path.is_empty() or path.ends_with("/") or path.ends_with("\\"):
        return false
    if not marked and not _is_supported_direct_file(location):
        return false
    # The old `type` label is based on the XP3 suffix alone. A directory can
    # carry that label, while EXE/HCB files are labelled `Directory`.
    if path.contains("://") and not path.begins_with("user://"):
        return marked
    return not DirAccess.dir_exists_absolute(path) and (marked or FileAccess.file_exists(path))

static func _seconds(value, maximum: int) -> int:
    if not (value is float or value is int) or not is_finite(float(value)) or value <= 0 or value > maximum:
        return 0
    return int(value)

static func _launch_file(game: Dictionary):
    var value = game.get(LaunchEntry.FIELD)
    if not value is String:
        return null
    if value.is_empty():
        return ""
    var entered: String = value.replace("\\", "/")
    var bytes := entered.to_utf8_buffer()
    if bytes.size() > MAXIMUM_PATH_BYTES or bytes.has(0) or entered.contains(":/") or \
            (entered.length() >= 2 and entered[1] == ":") or ".." in entered.split("/"):
        return null
    var relative := LaunchEntry.configured_relative_path(game)
    return null if relative.is_empty() else relative
