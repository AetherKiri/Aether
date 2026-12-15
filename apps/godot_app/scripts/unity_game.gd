extends RefCounted


static func _header(path: String) -> PackedByteArray:
    if not FileAccess.file_exists(path):
        return PackedByteArray()
    var file := FileAccess.open(path, FileAccess.READ)
    return file.get_buffer(mini(160, file.get_length())) if file != null else PackedByteArray()


static func _c_string(bytes: PackedByteArray, offset: int) -> String:
    if offset < 0 or offset >= bytes.size():
        return ""
    var end := bytes.find(0, offset)
    return bytes.slice(offset, end).get_string_from_ascii() if end > offset else ""


static func _serialized_format(header: PackedByteArray) -> int:
    if header.size() < 32 or header[8] != 0 or header[9] != 0 or header[10] != 0:
        return 0
    return header[11] if header[11] >= 9 and header[11] <= 22 else 0


static func _is_bundle(header: PackedByteArray) -> bool:
    return header.size() >= 8 and _c_string(header, 0) == "UnityFS"


static func backend(data: String) -> String:
    if FileAccess.file_exists(data.path_join("il2cpp_data/Metadata/global-metadata.dat")):
        return "IL2CPP"
    for assembly in ["Assembly-CSharp.dll", "UnityEngine.dll", "UnityEngine.CoreModule.dll"]:
        if FileAccess.file_exists(data.path_join("Managed").path_join(assembly)):
            return "Mono"
    return ""


static func _is_data(path: String) -> bool:
    return not backend(path).is_empty() and (_serialized_format(_header(path.path_join("globalgamemanagers"))) != 0 or _is_bundle(_header(path.path_join("data.unity3d"))))


static func directory(root: String, selection: String = "") -> String:
    if root.trim_suffix("/").get_file().to_lower().ends_with("_data") and _is_data(root):
        return "."
    var selected := ""
    if selection.get_extension().to_lower() == "exe" and selection != root:
        selected = selection.get_file().get_basename().to_lower() + "_data"
    var matches := _data_directories(root, selected)
    if matches.size() == 1:
        return matches[0]
    if not matches.is_empty() or not selected.is_empty():
        return ""
    # Some distributions keep the installed player under Game/<product> beside a launcher.
    var wrapper := root.path_join("Game")
    if not DirAccess.dir_exists_absolute(wrapper):
        return ""
    var manager := DirAccess.open(root)
    if manager == null or manager.is_link("Game"):
        return ""
    var candidates := _data_directories(wrapper, "")
    for match_name in candidates:
        matches.append("Game".path_join(match_name))
    var children := DirAccess.open(wrapper)
    for product in DirAccess.get_directories_at(wrapper):
        if children == null or children.is_link(product) or product.to_lower().ends_with("_data"):
            continue
        for match_name in _data_directories(wrapper.path_join(product), ""):
            matches.append("Game".path_join(product).path_join(match_name))
        if matches.size() > 1:
            return ""
    return matches[0] if matches.size() == 1 else ""


static func _data_directories(root: String, selected: String) -> PackedStringArray:
    var matches := PackedStringArray()
    for name in DirAccess.get_directories_at(root):
        var lower := name.to_lower()
        if lower.ends_with("_data") and (selected.is_empty() or selected == lower) and _is_data(root.path_join(name)):
            matches.append(name)
    # Localized releases can leave a second copy of the original data
    # directory behind. Only disambiguate when one player has a matching exe.
    if matches.size() > 1 and selected.is_empty():
        var players := {}
        for entry in DirAccess.get_files_at(root):
            if entry.get_extension().to_lower() == "exe":
                players[entry.get_basename().to_lower() + "_data"] = true
        var paired := PackedStringArray()
        for candidate in matches:
            if players.has(candidate.to_lower()):
                paired.append(candidate)
        if paired.size() == 1:
            return paired
    return matches


static func version(data: String) -> String:
    var header := _header(data.path_join("globalgamemanagers"))
    var format := _serialized_format(header)
    if format != 0:
        return _c_string(header, 48 if format >= 22 else 20)
    header = _header(data.path_join("data.unity3d"))
    if _is_bundle(header):
        # Signature, big-endian format, compatibility string, editor revision.
        var end := header.find(0, 12)
        if end >= 12:
            return _c_string(header, end + 1)
    return ""


# Keep the source revision in library metadata. These two patch windows
# match the native importer's generated release layouts, including TextCore.
static func mono_player_version(revision: String, available: PackedStringArray) -> String:
    var player := revision
    if revision.length() in [10, 11] and revision.ends_with("f1"):
        var patch := revision.substr(7, revision.length() - 9)
        var number := patch.to_int()
        if str(number) == patch:
            if revision.begins_with("2020.3.") and number >= 5 and number <= 48:
                player = "2020.3.48f1"
            elif revision.begins_with("2021.3.") and number >= 15 and number <= 45:
                player = "2021.3.45f1"
    return player if available.has(player) else ""


static func title(data: String) -> String:
    var info_path := data.path_join("app.info")
    if FileAccess.file_exists(info_path):
        var file := FileAccess.open(info_path, FileAccess.READ)
        if file != null:
            var lines := file.get_buffer(mini(file.get_length(), 4096)).get_string_from_utf8().split("\n")
            if lines.size() > 1:
                return lines[1].strip_edges()
    return ""
