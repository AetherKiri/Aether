extends RefCounted

const Metadata = preload("res://scripts/game_metadata.gd")

const FIELD := "launchFile"
const STARTUP_SCRIPT_FIELD := "startupScript"
const SUPPORTED_EXTENSIONS := ["exe", "xp3", "hcb", "pck"]
const VISUALARTS_LEGACY_RUNTIMES := ["avg32", "reallive", "uk2"]
const DIRECTORY_RUNTIME_KINDS := [
    "advhd",
    "renpy",
    "unity",
    "artemis",
    "exhibit",
    "bgi",
    "escude",
    "kaguya",
    "silky",
    "nekosdk",
    "csystem",
    "malie",
    "eagls",
    "ats",
    "tmrhiro",
    "majiro",
    "entisgls",
    "catsystem2",
    "qlie",
    "mages",
    "n2system",
    "systemnnn",
    "shiinario",
    "livemaker",
    "minori",
    "cmvs",
    "onscripter",
    "yuris",
    "siglus",
    "nexas",
    "luca",
    "softpal",
    "tyranoscript",
    "wa2",
    "xsystem4",
    "xsystem35",
    "system3",
    "systemc",
]
const YURIS_USER_STARTUP_CANDIDATES := [
    # The stock YU-RIS package enters through this script. It owns the
    # vendor logo/fade and title screen; start.txt is the fallback for older
    # projects that expose only their feature menu.
    "data/script/UserScript/SCENARIO_START.txt",
    "data/script/UserScript/SCENARIO_START.yst",
    "data/script/userscript/SCENARIO_START.txt",
    "data/script/userscript/SCENARIO_START.yst",
    "data/script/UserScript/start.txt",
    "data/script/UserScript/start.yst",
    "data/script/userscript/start.txt",
    "data/script/userscript/start.yst",
]
const RFVP_ENCODING_FIELD := "rfvpEncoding"
# Rust hashes the Nls enum name with the script path to locate save data.
const RFVP_SAVE_NLS := {"sjis": "ShiftJIS", "gbk": "GBK", "big5": "Big5", "cp949": "Cp949", "utf8": "UTF8"}


static func rfvp_encoding(game: Dictionary, override_value: String = "") -> String:
    for requested: String in [override_value, String(game.get(RFVP_ENCODING_FIELD, ""))]:
        var value := requested.strip_edges().to_lower()
        match value:
            "cp932", "shift-jis": value = "sjis"
            "cp936": value = "gbk"
            "cp950": value = "big5"
            "utf-8": value = "utf8"
        if value in RFVP_SAVE_NLS:
            return value
    return "sjis"


static func backfill(game: Dictionary, metadata: Dictionary) -> bool:
    var changed := false
    if not game.has(FIELD) and metadata.has(FIELD):
        game[FIELD] = metadata[FIELD]
        changed = true
    # Keep the encoding paired with the selected script. Existing keys,
    # including an empty automatic choice, belong to the user.
    if not game.has(RFVP_ENCODING_FIELD) and metadata.has(RFVP_ENCODING_FIELD):
        if String(game.get(FIELD, "")).is_empty() or game.get(FIELD) == metadata.get(FIELD):
            game[RFVP_ENCODING_FIELD] = metadata[RFVP_ENCODING_FIELD]
            changed = true
    return changed


static func configured_relative_path(game: Dictionary) -> String:
    var relative_path := _normalize_path(String(game.get(FIELD, "")))
    if relative_path.strip_edges().is_empty() or relative_path.is_absolute_path():
        return ""
    relative_path = relative_path.simplify_path()
    if relative_path == "." or relative_path == ".." or relative_path.begins_with("../"):
        return ""
    if not is_supported_file(relative_path):
        return ""
    return relative_path


static func resolve(game: Dictionary) -> String:
    # Whitespace is legal at either end of a POSIX path.  Library paths come
    # from the native picker and must remain byte-for-byte intact.
    var game_path := _normalize_path(String(game.get("path", "")))
    if game.get("archiveFileEntry", false):
        return game_path
    var relative_path := configured_relative_path(game)
    if game_path.is_empty() or relative_path.is_empty():
        return game_path
    return game_path.path_join(relative_path).simplify_path()


static func resolve_for_runtime(
    game: Dictionary, runtime_kind: String, requires_game_root: bool = false
) -> String:
    # Runtime providers and directory-based runtimes consume the game root. A
    # selected EXE/XP3 is only a legacy KiriKiri entry point and must not
    # replace the root passed to a provider probe/open pair.
    if requires_game_root or runtime_uses_directory(runtime_kind):
        # Preserve valid trailing spaces from native file-picker paths.
        var library_path := _normalize_path(String(game.get("path", "")))
        return library_path.get_base_dir() if game.get("archiveFileEntry", false) else library_path
    if runtime_kind.to_lower() == "rfvp" and String(game.get(FIELD, "")).strip_edges().is_empty():
        var root := _normalize_path(String(game.get("path", "")))
        if DirAccess.dir_exists_absolute(root):
            # An empty entry requests automatic HCB selection. The native
            # provider probes files; a directory falls back to KiriKiri.
            var hcb := Metadata.hcb_launch_file(root)
            if not hcb.is_empty():
                return root.path_join(hcb)
    return resolve(game)


static func normalize_qlie_startup_script(entry: String) -> String:
    var relative := _normalize_path(entry.strip_edges())
    if relative.is_empty() or relative.begins_with("/") or relative.contains(":"):
        return ""
    for component in relative.split("/"):
        if component.is_empty() or component == "." or component == "..":
            return ""
    return relative


static func normalize_luca_startup_script(entry: String) -> String:
    var name := entry.strip_edges()
    if name in [".", ".."] or name.contains("/") or name.contains("\\") or name.contains(":"):
        return ""
    return name


static func resolve_startup_script(runtime_kind: String, root: String, entry: String) -> String:
    # Archive backends consume logical names, not filesystem paths.
    if runtime_kind in ["qlie", "luca"] or entry.is_empty() or entry.begins_with("/"):
        return entry
    return root.path_join(entry)


static func runtime_uses_directory(runtime_kind: String) -> bool:
    var kind := runtime_kind.to_lower()
    return DIRECTORY_RUNTIME_KINDS.has(kind) or VISUALARTS_LEGACY_RUNTIMES.has(kind)


static func default_yuris_startup_script(game_root: String) -> String:
    # YU-RIS projects conventionally expose their first interactive screen as
    # data/script/UserScript/start.txt.  The native engine's SYSTEM_START
    # bootstrap is useful for authored games, but the stock system demo is
    # entered through this UserScript menu.  Keep this discovery here so the
    # headful launcher and probes share the same path convention without
    # hard-coding a particular package.
    var root := _normalize_path(game_root)
    if root.is_empty():
        return ""
    for relative_path in YURIS_USER_STARTUP_CANDIDATES:
        var candidate := root.path_join(relative_path)
        if FileAccess.file_exists(candidate):
            return candidate
    return ""


static func is_supported_file(path: String) -> bool:
    return SUPPORTED_EXTENSIONS.has(path.get_extension().to_lower())


static func relative_path_for_selection(game_path: String, selected_path: String) -> String:
    var root := _normalize_path(game_path).simplify_path().trim_suffix("/")
    var selected := _normalize_path(selected_path).simplify_path()
    if root.strip_edges().is_empty() or selected.strip_edges().is_empty() or not is_supported_file(selected):
        return ""
    var root_prefix := root + "/"
    if not selected.begins_with(root_prefix):
        return ""
    var relative_path := selected.substr(root_prefix.length())
    if relative_path.is_empty() or relative_path == ".." or relative_path.begins_with("../"):
        return ""
    return relative_path


static func _normalize_path(path: String) -> String:
    return path.replace("\\", "/")
