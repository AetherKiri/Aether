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
    var result := ""
    for name in DirAccess.get_directories_at(root):
        var lower := name.to_lower()
        if lower.ends_with("_data") and (selected.is_empty() or selected == lower) and _is_data(root.path_join(name)):
            if not result.is_empty():
                return ""
            result = name
    return result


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


static func title(data: String) -> String:
    var info_path := data.path_join("app.info")
    if FileAccess.file_exists(info_path):
        var file := FileAccess.open(info_path, FileAccess.READ)
        if file != null:
            var lines := file.get_buffer(mini(file.get_length(), 4096)).get_string_from_utf8().split("\n")
            if lines.size() > 1:
                return lines[1].strip_edges()
    return ""
