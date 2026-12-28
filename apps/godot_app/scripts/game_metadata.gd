class_name GameMetadata
extends RefCounted

const TyranoAsar = preload("res://scripts/tyrano_asar.gd")
const UnityGame = preload("res://scripts/unity_game.gd")
const RUNTIME_KIRIKIRI := "kirikiri"
const RUNTIME_ONSCRIPTER := "onscripter"
const RUNTIME_RFVP := "rfvp"
const RUNTIME_CMVS := "cmvs"
const RUNTIME_ARTEMIS := "artemis"
const RUNTIME_SIGLUS := "siglus"
const RUNTIME_CATSYSTEM2 := "catsystem2"
const RUNTIME_TYRANO := "tyranoscript"
const RUNTIME_RENPY := "renpy"
const RUNTIME_MAGES := "mages"
const RUNTIME_N2SYSTEM := "n2system"
const RUNTIME_XSYSTEM4 := "xsystem4"
const RUNTIME_XSYSTEM35 := "xsystem35"
const RUNTIME_SYSTEM3 := "system3"
const RUNTIME_YURIS := "yuris"
const RUNTIME_SYSTEMC := "systemc"
const RUNTIME_EXHIBIT := "exhibit"
const RUNTIME_SHIINARIO := "shiinario"
const RUNTIME_LIVEMAKER := "livemaker"

static func inspect(path: String) -> Dictionary:
    var root := path
    if FileAccess.file_exists(root):
        root = root.get_base_dir()
    var result := {
        "engine": RUNTIME_KIRIKIRI,
        "title": "",
        "titleCandidates": PackedStringArray(),
        "launchFile": "",
        "signals": PackedStringArray(),
    }
    if root.is_empty() or not DirAccess.dir_exists_absolute(root):
        return result

    var files := _file_names(root)
    var tyrano_entry := tyrano_entry_file(root)
    var renpy_directory := renpy_game_directory(root)
    var unity_directory := UnityGame.directory(root, path)
    var hcb := hcb_launch_file(root, path)
    var godot_pack := godot_pack_file(root, path)
    if not godot_pack.is_empty():
        result.engine = "godot"
        result.launchFile = godot_pack
        result.signals.append("godot-resource-pack")
    elif not tyrano_entry.is_empty():
        result.engine = RUNTIME_TYRANO
        result.launchFile = tyrano_entry
        result.signals.append("tyranoscript-asar-project" if tyrano_entry.ends_with(".asar") else "tyranoscript-web-project")
    elif not renpy_directory.is_empty():
        result.engine = RUNTIME_RENPY
        result.signals.append("renpy-game-directory")
    elif not unity_directory.is_empty():
        result.engine = "unity"
        result.unityDirectory = unity_directory
        result.signals.append("unity-player-data")
    elif is_systemnnn_directory(root):
        result.engine = "systemnnn"
        result.signals.append("systemnnn-sys-spt")
    elif is_shiinario_directory(root):
        result.engine = RUNTIME_SHIINARIO
        result.signals.append("shiinario-rio-ini-warc")
    elif is_n2system_directory(root):
        result.engine = RUNTIME_N2SYSTEM
        result.signals.append("n2system-profile-or-npa")
    elif _has_system4_game(files):
        result.engine = RUNTIME_XSYSTEM4
        result.signals.append("system4-ain-ini")
    elif _has_suffix(files, "sa.ald") or files.has("adisk.ald"):
        result.engine = RUNTIME_XSYSTEM35
        result.signals.append("system35-scenario-ald")
    elif (files.has("adisk.dat") or files.has("gdisk.dat") or files.has("agame.dat") or files.has("adisk.pat")) and (files.has("acg.dat") or files.has("gcg.dat")):
        result.engine = RUNTIME_SYSTEM3
        result.signals.append("system3-dat")
    elif is_cmvs_directory(root):
        result.engine = RUNTIME_CMVS
        result.signals.append("cmvs-ps2a-cpz")
    elif files.has("exhibit.ini") and (_has_extension(files, "rld") or
            _has_extension(_file_names(root.path_join("rld")), "rld")):
        result.engine = RUNTIME_EXHIBIT
        result.signals.append("exhibit-ini-rld")
    elif not hcb.is_empty():
        result.engine = RUNTIME_RFVP
        result.signals.append("fvp-hcb")
        result.launchFile = hcb
    elif (
        files.has("0.txt")
        or files.has("00.txt")
        or files.has("nscr_sec.dat")
        or files.has("nscript.___")
        or files.has("nscript.dat")
        or _has_prefix(files, "onscript.nt")
    ):
        result.engine = RUNTIME_ONSCRIPTER
        result.signals.append("onscript-marker")
    elif _is_catsystem2_package(files):
        # CatSystem2 titles commonly ship a Windows launcher beside loose or
        # packed INT resources.  Keep the directory as the launch path so the
        # provider can mount those resources instead of sending cs2.exe to
        # the legacy KiriKiri storage layer.
        result.engine = RUNTIME_CATSYSTEM2
        result.signals.append("catsystem2-marker")
    elif files.has("yu-ris.exe") \
        or FileAccess.file_exists(root.path_join("data/script/system_start.yst")) \
        or FileAccess.file_exists(root.path_join("data/script/system_start.txt")) \
        or _is_compiled_yuris_package(root, files):
        # YU-RIS projects keep the Windows launcher beside the project data;
        # the portable provider consumes the project directory, not the PE
        # file itself.
        result.engine = RUNTIME_YURIS
        result.signals.append("yuris-marker")
        result.launchFile = "yu-ris.exe" if files.has("yu-ris.exe") else ""
    elif files.has("system.ini") and _is_artemis_package(
        files,
        _read_text(root.path_join("system.ini"))
    ):
        result.engine = RUNTIME_ARTEMIS
        result.signals.append("artemis-system-ini")
        var ini := _read_text(root.path_join("system.ini"))
        if (
            _has_extension(files, "pfs")
            and _value_after(ini, "BOOT").to_lower().ends_with(".iet")
        ):
            result.signals.append("artemis-pfs-boot")
    elif _has_extension(files, "pfs") and (
        not _has_extension(files, "xp3") or _only_virtual_xp3_files(root)
    ):
        # A number of Artemis releases keep system.ini inside root.pfs rather
        # than beside the archive.  There is no loose marker for the metadata
        # scanner to read, but PF archives are an engine-specific container;
        # classify the directory as Artemis so the launcher passes the game
        # root to the provider instead of handing Untei.exe to KiriKiri.
        result.engine = RUNTIME_ARTEMIS
        result.signals.append("artemis-pfs-archive")
    elif (
        files.has("gameexe.ini")
        or files.has("gameexe.dat")
        or files.has("scene.pck")
        or files.has("gameexezh.dat")
        or files.has("scenezh.pck")
    ):
        result.engine = RUNTIME_SIGLUS
        result.signals.append("siglus-marker")
    elif _is_mages_package(files):
        # MAGES PC releases carry MPK archives and a Windows launcher. The
        # launcher is not a readable storage file on iOS/macOS; pass the
        # directory to the embedded MAGES provider instead.
        result.engine = RUNTIME_MAGES
        result.signals.append("mages-mpk-marker")
    elif is_livemaker_directory(root):
        result.engine = RUNTIME_LIVEMAKER
        result.signals.append("livemaker-vf")
    else:
        result.signals.append("kirikiri-xp3-or-default")

    if result.engine == RUNTIME_KIRIKIRI and not (
        files.has("startup.tjs")
        or _file_names(root.path_join("data")).has("startup.tjs")
    ):
        # Loose KiriKiri projects may keep their scripts in data/ while
        # sibling XP3s contain only images and audio. Let the native loader
        # resolve the directory instead of selecting an arbitrary resource pack.
        var launch := _first_file(root, [".exe", ".xp3"])
        if not launch.is_empty():
            result.launchFile = launch
    return with_title_metadata(root, result, renpy_directory, true)

static func with_title_metadata(
    root: String, result: Dictionary, renpy_directory: String = "", record_content_signals: bool = false
) -> Dictionary:
    result.title = ""
    result.titleCandidates = PackedStringArray()
    if root.is_empty() or not DirAccess.dir_exists_absolute(root):
        return result
    var candidates: PackedStringArray = []
    if result.engine == "unity":
        var data := root.path_join(String(result.unityDirectory)).simplify_path()
        result.unityVersion = UnityGame.version(data)
        result.unityBackend = UnityGame.backend(data)
        candidates.append(UnityGame.title(data))
    elif result.engine == "godot":
        var pack_name := String(result.get("launchFile", "")).get_file().get_basename()
        if pack_name.to_lower() not in ["", "data", "game", "project"]:
            candidates.append(pack_name)
    elif result.engine == RUNTIME_TYRANO:
        var tyrano_entry := String(result.launchFile)
        var config: String
        if tyrano_entry.ends_with(".asar"):
            var archive := TyranoAsar.new()
            if archive.open(root.path_join(tyrano_entry)):
                config = archive.read_text("data/system/Config.tjs")
        else:
            config = _read_text(root.path_join(tyrano_entry).get_base_dir().path_join("data/system/Config.tjs"))
        var title_pattern := RegEx.new()
        title_pattern.compile('(?m)^\\s*;?System\\.title\\s*=\\s*"([^"\\r\\n]+)"')
        var title_match := title_pattern.search(config)
        if title_match != null:
            candidates.append(title_match.get_string(1))
    elif result.engine == RUNTIME_RENPY:
        var options := _read_text(root.path_join(renpy_directory).path_join("options.rpy"))
        var pattern := RegEx.new()
        pattern.compile('(?m)^\\s*define\\s+config\\.name\\s*=\\s*_?\\(?\\s*"([^"\\r\\n]+)"')
        var title_match := pattern.search(options)
        if title_match != null:
            candidates.append(title_match.get_string(1))
    elif result.engine == RUNTIME_ARTEMIS and result.signals.has("artemis-system-ini"):
        var save_path := _value_after(_read_text(root.path_join("system.ini")), "SAVEPATH")
        if not save_path.is_empty():
            candidates.append(save_path.replace("\\\\", "/").get_file())
    for marker in ["README.md", "title.ini", "title.ks", "startup.tjs", "config.tjs"]:
        var marker_path := root.path_join(marker)
        if FileAccess.file_exists(marker_path):
            var text := _read_text(marker_path)
            candidates.append_array(_extract_title_candidates(text))
            if record_content_signals:
                result.signals.append("content:" + marker)
    candidates.append_array(_title_from_path(root))
    candidates = _unique_nonempty(candidates)
    result.titleCandidates = candidates
    if not candidates.is_empty():
        result.title = candidates[0]
    return result

static func is_godot_pack(path: String) -> bool:
    if path.get_extension().to_lower() != "pck":
        return false
    var file := FileAccess.open(path, FileAccess.READ)
    return file != null and file.get_length() >= 96 and file.get_buffer(4).get_string_from_ascii() == "GDPC"

static func godot_pack_file(root: String, preferred: String = "") -> String:
    var candidates := DirAccess.get_files_at(root)
    var selected := preferred.get_file() if preferred.get_extension().to_lower() == "pck" else ""
    var names: Array[String] = []
    if selected in candidates:
        names.append(selected)
    var other: Array[String] = []
    for name in candidates:
        if name.get_extension().to_lower() != "pck" or name in names:
            continue
        if name.get_basename().to_lower() == root.get_file().to_lower() or FileAccess.file_exists(root.path_join(name.get_basename() + ".exe")):
            names.append(name)
        else:
            other.append(name)
    names.append_array(other)
    for name in names:
        if is_godot_pack(root.path_join(name)):
            return name
    return ""

static func tyrano_entry_file(root: String) -> String:
    # A normal HTML export and an unpacked Electron export both carry their
    # own engine. An arbitrary index.html must not be classified as Tyrano.
    for relative in ["index.html", "resources/app/index.html", "app/index.html"]:
        var directory := root.path_join(relative).get_base_dir()
        if (
            FileAccess.file_exists(root.path_join(relative))
            and FileAccess.file_exists(directory.path_join("tyrano/tyrano.js"))
            and FileAccess.file_exists(directory.path_join("tyrano/plugins/kag/kag.js"))
            and FileAccess.file_exists(directory.path_join("data/system/Config.tjs"))
        ):
            return relative
    for relative in ["resources/app.asar", "app.asar"]:
        if not FileAccess.file_exists(root.path_join(relative)):
            continue
        var archive := TyranoAsar.new()
        if archive.open(root.path_join(relative)) and archive.is_tyrano_project():
            return relative
    return ""

static func renpy_game_directory(root: String) -> String:
    for relative in ["game", "Contents/Resources/autorun/game", "."]:
        var directory := root.path_join(relative)
        if _has_renpy_scripts(directory, 3 if relative != "." or root.get_file().to_lower() == "game" else 0):
            return relative
    return ""

static func _has_renpy_scripts(root: String, depth: int) -> bool:
    var directory := DirAccess.open(root)
    if directory == null:
        return false
    for name in directory.get_files():
        var extension := name.get_extension().to_lower()
        if extension == "rpy":
            return true
        if extension not in ["rpyc", "rpa"]:
            continue
        var file := FileAccess.open(root.path_join(name), FileAccess.READ)
        if file == null:
            continue
        var signature := file.get_buffer(10).get_string_from_ascii()
        if extension == "rpyc" and signature.begins_with("RENPY RPC2"):
            return true
        if extension == "rpa" and signature.left(8) in ["RPA-3.0 ", "RPA-2.0 ", "RPA-R.A "]:
            return true
    if depth > 0:
        for name in directory.get_directories():
            if name in ["cache", "saves", "savedata", "renpy", "lib", ".git"] or directory.is_link(name):
                continue
            if _has_renpy_scripts(root.path_join(name), depth - 1):
                return true
    return false

static func _is_compiled_yuris_package(root: String, files: PackedStringArray) -> bool:
    # Retail launchers are named after the game. Recognize the compiler's
    # file signatures instead of requiring the SDK's yu-ris.exe filename.
    for relative_path in ["ysbin/yscfg.ybn", "ysbin/ysc.ybn", "yscfg.ybn", "ysc.ybn"]:
        var file := FileAccess.open(root.path_join(relative_path), FileAccess.READ)
        if file == null or file.get_length() < 16:
            continue
        var magic := file.get_buffer(4).get_string_from_ascii()
        if magic == "YSCF" or magic == "YSCM":
            return true
    # Native compiled distributions can place their archives in pac/. Limit
    # discovery to these two roots so a parent never adopts a sibling game.
    for pack_root in [root, root.path_join("pac")]:
        var entries := files if pack_root == root else _file_names(pack_root)
        for entry in entries:
            if entry.get_extension().to_lower() != "ypf":
                continue
            var file := FileAccess.open(pack_root.path_join(entry), FileAccess.READ)
            if file != null and file.get_length() >= 32 \
                and file.get_buffer(4) == PackedByteArray([89, 80, 70, 0]):
                return true
    return false

static func hcb_launch_file(root: String, requested: String = "") -> String:
    var entries := hcb_launch_files(root)
    if FileAccess.file_exists(requested) and entries.has(requested.get_file()):
        return requested.get_file()
    for entry in entries:
        if not entry.begins_with("."):
            return entry
    return entries[0] if not entries.is_empty() else ""


static func hcb_launch_files(root: String) -> PackedStringArray:
    var result := PackedStringArray()
    var dir := DirAccess.open(root)
    if dir == null:
        return result
    dir.include_hidden = true
    var entries := dir.get_files()
    entries.sort()
    for entry in entries:
        if entry.get_extension().to_lower() != "hcb":
            continue
        var file := FileAccess.open(root.path_join(entry), FileAccess.READ)
        if file == null or file.get_length() < 17 or file.get_length() > 64 * 1024 * 1024:
            continue
        var descriptor := file.get_32()
        if descriptor < 4 or descriptor > file.get_length() - 13:
            continue
        file.seek(descriptor)
        var start := file.get_32()
        if start < 4 or start >= descriptor:
            continue
        file.get_16() # nonvolatile globals
        file.get_16() # volatile globals
        if file.get_8() > 15:
            continue
        file.get_8() # reserved mode byte
        var title_length := file.get_8()
        if file.get_position() + title_length + 4 > file.get_length():
            continue
        file.seek(file.get_position() + title_length)
        var syscall_count := file.get_16()
        var valid := true
        for _index in range(syscall_count):
            if file.get_position() + 2 > file.get_length():
                valid = false
                break
            file.get_8() # argument count
            var name_length := file.get_8()
            if file.get_position() + name_length + 2 > file.get_length():
                valid = false
                break
            file.seek(file.get_position() + name_length)
        if not valid or file.get_position() + 2 > file.get_length():
            continue
        result.append(entry)
    return result


static func _file_names(root: String) -> PackedStringArray:
    var result: PackedStringArray = []
    var dir := DirAccess.open(root)
    if dir == null:
        return result
    dir.list_dir_begin()
    var entry := dir.get_next()
    while not entry.is_empty():
        if not dir.current_is_dir():
            result.append(entry.to_lower())
        entry = dir.get_next()
    dir.list_dir_end()
    return result

static func _first_file(root: String, extensions: Array) -> String:
    var dir := DirAccess.open(root)
    if dir == null:
        return ""
    var executable_fallback := ""
    var archive_fallback := ""
    dir.list_dir_begin()
    var entry := dir.get_next()
    while not entry.is_empty():
        if not dir.current_is_dir():
            var lower := entry.to_lower()
            if extensions.has("." + lower.get_extension()):
                # A KiriKiri Windows executable is not a readable storage
                # file on macOS/iOS. Prefer the game's data archive whenever
                # both a launcher and an XP3 archive are present.
                if lower == "data.xp3":
                    dir.list_dir_end()
                    return entry
                if lower.ends_with(".xp3"):
                    if archive_fallback.is_empty():
                        archive_fallback = entry
                elif executable_fallback.is_empty():
                    executable_fallback = entry
        entry = dir.get_next()
    dir.list_dir_end()
    if not archive_fallback.is_empty():
        return archive_fallback
    return executable_fallback

static func _has_prefix(values: PackedStringArray, prefix: String) -> bool:
    for value in values:
        if value.begins_with(prefix):
            return true
    return false

static func _has_system4_game(files: PackedStringArray) -> bool:
    var has_script := _has_extension(files, "ain")
    if files.has("system40.ini") or files.has("alicestart.ini"):
        if has_script:
            return true
    if files.has("alicestart2.ini") and files.has("haru_c.ain"):
        return true
    if files.has("alicestart.chs") and files.has("chs.tbl"):
        if has_script:
            return true
        for name in files:
            if name != "alicestart.chs" and name.ends_with(".chs"):
                return true
    return false

static func _only_virtual_xp3_files(root: String) -> bool:
    var found := false
    for name in DirAccess.get_files_at(root):
        if name.get_extension().to_lower() != "xp3":
            continue
        var file := FileAccess.open(root.path_join(name), FileAccess.READ)
        if file == null or file.get_buffer(4) != PackedByteArray([69, 86, 66, 0]):
            return false
        found = true
    return found

static func _has_extension(values: PackedStringArray, extension: String) -> bool:
    var normalized := extension.to_lower().trim_prefix(".")
    for value in values:
        if value.get_extension() == normalized:
            return true
    return false

static func _is_artemis_package(files: PackedStringArray, ini: String) -> bool:
    if ini.findn("Artemis") >= 0:
        return true
    var boot := _value_after(ini, "BOOT").replace("\\", "/")
    return _has_extension(files, "pfs") and boot.to_lower().ends_with(".iet")

static func _is_catsystem2_package(files: PackedStringArray) -> bool:
    var has_int := _has_extension(files, "int")
    var has_cs2_executable := files.has("cs2.exe")
    var has_cs2_config := files.has("cs2confx.dll")
    var has_boot_descriptor := files.has("boot.dfn")
    var has_kcs_script := files.has("kcs.int")
    if has_cs2_executable and (has_int or has_boot_descriptor):
        return true
    if has_cs2_config and has_boot_descriptor and has_kcs_script:
        return true
    return has_boot_descriptor and has_kcs_script and has_int


static func _is_mages_package(files: PackedStringArray) -> bool:
    # Require a distinguishing content archive so unrelated MPK-only
    # directories are not sent to the MAGES VM.
    return files.has("script.mpk") and files.has("system.mpk") and (
        files.has("bg1.mpk")
        or files.has("chara.mpk")
        or files.has("model.mpk")
    )

static func is_systemnnn_directory(root: String) -> bool:
    if FileAccess.file_exists(root.path_join("spt/sys.spt")):
        return true
    for folder in DirAccess.get_directories_at(root):
        if folder.to_lower() == "spt" and _file_names(root.path_join(folder)).has("sys.spt"):
            return true
    return false


static func _is_warc_archive(path: String) -> bool:
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null or file.get_length() < 8:
        return false
    var header := file.get_buffer(8)
    if header.size() != 8:
        return false
    var magic := header.slice(0, 7).get_string_from_ascii()
    var minor := header[7]
    return magic == "WARC 1." and minor >= 48 and minor <= 55


static func _is_shiinario_ini(path: String) -> bool:
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null:
        return false
    var length := file.get_length()
    if length <= 0 or length > 1024 * 1024:
        return false
    var data := file.get_buffer(mini(length, 64 * 1024))
    var offset := 0
    if data.size() >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF:
        offset = 3
    var sjis_header := PackedByteArray([0x5B, 0x92, 0xC5, 0x96, 0xBC, 0x97, 0xA2, 0x8F, 0x8F])
    var utf8_header := PackedByteArray([0x5B, 0xE6, 0xA4, 0x8E, 0xE5, 0x90, 0x8D, 0xE9, 0x87, 0x8C, 0xE7, 0xB7, 0x92])
    var ascii_header := "[rio shiina"
    while offset < data.size():
        var end := offset
        while end < data.size() and data[end] != 10:
            end += 1
        var start := offset
        while start < end and data[start] in [9, 11, 12, 13, 32]:
            start += 1
        var stop := end
        while stop > start and data[stop - 1] in [9, 11, 12, 13, 32]:
            stop -= 1
        if stop > start and data[start] != 59: # ';'
            var line := data.slice(start, stop)
            if line.size() >= sjis_header.size() and line.slice(0, sjis_header.size()) == sjis_header:
                return true
            if line.size() >= utf8_header.size() and line.slice(0, utf8_header.size()) == utf8_header:
                return true
            if line.size() >= ascii_header.length() and line.slice(0, ascii_header.length()).get_string_from_ascii().to_lower() == ascii_header:
                return true
            return false
        offset = end + 1
    return false


static func is_shiinario_directory(root: String) -> bool:
    var has_warc := false
    var has_ini := false
    for name in DirAccess.get_files_at(root):
        var ext := name.get_extension().to_lower()
        if not has_warc and ext == "war":
            has_warc = _is_warc_archive(root.path_join(name))
        elif not has_ini and ext == "ini":
            has_ini = _is_shiinario_ini(root.path_join(name))
        if has_warc and has_ini:
            return true
    return false


static func is_livemaker_directory(root: String) -> bool:
    for name in DirAccess.get_files_at(root):
        var ext := name.get_extension().to_lower()
        if ext not in ["exe", "dat", "ext"] or name.to_lower() in ["save.dat", "install.dat"]:
            continue
        var file := FileAccess.open(root.path_join(name), FileAccess.READ)
        if file == null or file.get_length() < 32:
            continue
        var limit := file.get_length()
        var start := 0
        if ext == "exe":
            if file.get_16() != 0x5a4d: # MZ
                continue
            limit -= 6
            file.seek(limit)
            start = file.get_32()
            if file.get_16() != 0x766c or start < 2 or start + 32 > limit: # lv
                continue
        file.seek(start)
        if file.get_16() != 0x6676: # vf
            continue
        var version := file.get_32()
        var count := file.get_32()
        if version >= 100 and version <= 103 and count > 0 and count <= 1000000 and count * 22 <= limit - start - 10:
            return true
    return false


static func is_n2system_directory(root: String) -> bool:
    # An explicit Aether profile opts this directory into NitroSharp. Generic
    # profiles.json files need engine-specific fields; NPA extensions alone
    # are insufficient because other Nitroplus engines also use that suffix.
    var directory := DirAccess.open(root)
    if directory == null:
        return false
    var npa_markers := 0
    var names: Dictionary = {}
    var pak_markers := 0
    for name in directory.get_files():
        var lower := name.to_lower()
        names[lower] = true
        if lower in ["script.pak", "system.pak"]:
            var pak := FileAccess.open(root.path_join(name), FileAccess.READ)
            if pak != null and pak.get_length() >= 0x108:
                pak.big_endian = false
                var version := pak.get_32()
                pak.seek(0x104)
                if version == 3 and pak.get_32() == 100:
                    pak_markers += 1
        if lower == "aether-n2system.json":
            return true
        if lower == "profiles.json":
            var parsed: Variant = JSON.parse_string(_read_text(root.path_join(name)))
            if _is_n2system_profile(parsed):
                return true
        if lower in ["nss.npa", "system.npa"]:
            var file := FileAccess.open(root.path_join(name), FileAccess.READ)
            if file != null and file.get_buffer(7) == PackedByteArray([0x4e, 0x50, 0x41, 1, 0, 0, 0]):
                npa_markers += 1
    return npa_markers == 2 or (pak_markers == 2
        and (names.has("sys.ini") or names.has("sys_cn.ini"))
        and (names.has("game.ini") or names.has("game_cn.ini")))

static func _is_n2system_profile(parsed: Variant) -> bool:
    if not parsed is Dictionary or not parsed.has("activeProfile"):
        return false
    var selected: Dictionary = parsed.duplicate()
    var active: Variant = parsed.get("activeProfile")
    if active != null:
        if not active is String:
            return false
        var profiles: Variant = parsed.get("profiles")
        if not profiles is Dictionary or not profiles.get(active) is Dictionary:
            return false
        selected.merge(profiles[active], true)
    return selected.get("product.name") is String and selected.get("designResolution") is String

static func _read_text(path: String) -> String:
    var file := FileAccess.open(path, FileAccess.READ)
    if file == null or file.get_length() > 1024 * 1024:
        return ""
    return file.get_as_text()

static func _value_after(text: String, key: String) -> String:
    for line in text.split("\n"):
        var trimmed := line.strip_edges()
        var equals := trimmed.find("=")
        if equals >= 0 and trimmed.left(equals).strip_edges().to_upper() == key.to_upper():
            return trimmed.substr(equals + 1).strip_edges()
    return ""

static func _extract_title_candidates(text: String) -> PackedStringArray:
    var result: PackedStringArray = []
    for line in text.split("\n"):
        var value := line.strip_edges()
        if value.begins_with("#") or value.begins_with(";") or value.length() < 3:
            continue
        for key in ["title", "name", "game", "product"]:
            if value.to_lower().begins_with(key + "="):
                var candidate := value.substr(value.find("=") + 1).strip_edges()
                if candidate.length() >= 3 and candidate.length() <= 160:
                    result.append(candidate)
    return result

static func _title_from_path(root: String) -> PackedStringArray:
    var result: PackedStringArray = []
    var name := root.get_file().replace("_aetherkiri", "").strip_edges()
    if not name.is_empty():
        result.append(name)
    return result

static func _unique_nonempty(values: PackedStringArray) -> PackedStringArray:
    var result: PackedStringArray = []
    var seen := {}
    for value in values:
        var normalized := value.strip_edges()
        if normalized.is_empty() or seen.has(normalized):
            continue
        seen[normalized] = true
        result.append(normalized)
    return result

static func _has_suffix(files: PackedStringArray, suffix: String) -> bool:
    for name in files:
        if name.ends_with(suffix):
            return true
    return false

static func is_cmvs_directory(root: String) -> bool:
    var pack := root.path_join("data/pack")
    var archive := FileAccess.open(pack.path_join("script.cpz"), FileAccess.READ)
    if archive == null or archive.get_buffer(3).get_string_from_ascii() != "CPZ":
        return false
    for name in ["start.ps3", "start.ps2"]:
        var script := FileAccess.open(pack.path_join(name), FileAccess.READ)
        if script != null and script.get_buffer(4).get_string_from_ascii() == "PS2A":
            return true
    return false
