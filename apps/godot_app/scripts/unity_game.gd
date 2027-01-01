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


# The 32-bit ABI is validated against the 2022.3.26 player and its asset alias.
# The host must still advertise the requested IL2CPP revision.
static func supports_x86_il2cpp(revision: String) -> bool:
    return revision in ["2022.3.26f1", "2022.3.62f3"]


# Only inspect the selected player's sibling DLL. A 32-bit launcher or a
# managed AnyCPU assembly says nothing about the native IL2CPP architecture.
static func has_x86_game_assembly(data: String) -> bool:
    var parent := data.get_base_dir()
    var directory := DirAccess.open(parent)
    if directory == null:
        return false
    var assembly := ""
    for name in directory.get_files():
        if name.to_lower() != "gameassembly.dll":
            continue
        if not assembly.is_empty() or directory.is_link(name):
            return false
        assembly = parent.path_join(name)
    if assembly.is_empty():
        return false
    var file := FileAccess.open(assembly, FileAccess.READ)
    if file == null or file.get_length() < 64:
        return false
    var dos := file.get_buffer(64)
    if dos.size() != 64 or dos.decode_u16(0) != 0x5a4d:
        return false
    var offset := dos.decode_s32(60)
    # Signature, COFF header and standard PE32 optional header. Leave
    # malformed or unfamiliar images to the native loader's diagnostics.
    const OPTIONAL_SIZE := 224
    const PE_SIZE := 24 + OPTIONAL_SIZE
    if offset < 64 or offset > file.get_length() - PE_SIZE:
        return false
    file.seek(offset)
    var pe := file.get_buffer(PE_SIZE)
    if pe.size() != PE_SIZE or pe.decode_u32(0) != 0x4550 or pe.decode_u16(4) != 0x014c:
        return false
    var sections := pe.decode_u16(6)
    var headers := pe.decode_u32(24 + 60)
    if sections == 0 or headers < offset + PE_SIZE + 40 * sections:
        return false
    if headers >= file.get_length() or pe.decode_u32(24 + 56) <= headers:
        return false
    # Executable DLL, Windows GUI/console subsystem and no CLR directory.
    return pe.decode_u16(20) == OPTIONAL_SIZE and (pe.decode_u16(22) & 0x2002) == 0x2002 \
        and pe.decode_u16(24) == 0x10b and pe.decode_u16(24 + 68) in [2, 3] \
        and pe.decode_u32(24 + 92) == 16 and pe.decode_u64(24 + 96 + 14 * 8) == 0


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
    # An archive can add up to two enclosing folders. Only follow a
    # unique directory so a collection never selects an arbitrary player.
    var prefix := ""
    for depth in range(2):
        var parent := root if prefix.is_empty() else root.path_join(prefix)
        var manager := DirAccess.open(parent)
        if manager == null:
            return ""
        var children := PackedStringArray()
        for child in manager.get_directories():
            if manager.is_link(child) or child.begins_with(".") or child == "__MACOSX":
                continue
            var lower := child.to_lower()
            if lower == "savedata" or lower.ends_with("_data"):
                continue
            if child == "Game":
                var player := _installed_player(parent.path_join(child))
                return player if prefix.is_empty() or player.is_empty() else prefix.path_join(player)
            children.append(child)
        if children.size() != 1:
            return ""
        prefix = children[0] if prefix.is_empty() else prefix.path_join(children[0])
        matches = _data_directories(root.path_join(prefix), "")
        if not matches.is_empty():
            return prefix.path_join(matches[0]) if matches.size() == 1 else ""
    return ""


static func _installed_player(wrapper: String) -> String:
    var matches := PackedStringArray()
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
    var directory := DirAccess.open(root)
    if directory == null:
        return matches
    for name in directory.get_directories():
        if directory.is_link(name):
            continue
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


# Match only revisions covered by the native importer. Keep the original
# version in the library and pass the selected player to each host.
static func mono_player_version(revision: String, available: PackedStringArray) -> String:
    var player := revision
    if revision == "2017.3.1f1":
        player = "2017.4.8f1"
    elif revision == "2019.4.20f1" and OS.get_name() == "Android":
        player = "2019.4.40f1"
    elif revision == "2021.3.5f1":
        player = "2021.3.45f1"
    elif revision in ["2022.3.0f1", "2022.3.62f2"]:
        player = "2022.3.26f1"
    elif revision == "6000.2.6f2":
        player = "6000.3.12f1"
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
