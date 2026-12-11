extends SceneTree

const Config = preload("res://scripts/game_text_config.gd")
const SYSTEMC = preload("res://scripts/systemc_engine_options.gd")
const YURIS = preload("res://scripts/yuris_engine_options.gd")
const LaunchEntry = preload("res://scripts/game_launch_entry.gd")
const IOS_OLD_ROOT := "/private/var/mobile/Containers/Data/Application/11111111-1111-4111-8111-111111111111/Documents/Games/"

var failures := 0

func _initialize() -> void:
    call_deferred("_run")

func _expect(condition: bool, message: String) -> void:
    if not condition:
        failures += 1
        push_error(message)

func _write(path: String, contents: String) -> void:
    var file := FileAccess.open(path, FileAccess.WRITE)
    file.store_string(contents)
    file.close()

func _folder(base: String, relative: String) -> String:
    var path := base.path_join(relative)
    DirAccess.make_dir_recursive_absolute(path)
    return path

func _read(path: String) -> Dictionary:
    return JSON.parse_string(FileAccess.get_file_as_string(path))

func _run() -> void:
    var fixture := DirAccess.create_temp("aether-legacy-text")
    var base := fixture.get_current_dir()
    var title := _folder(base, "遊戲")
    var config := title.path_join("aether_config.json")
    var source := {
        "text": {"font_file": "", "future": [true, false]},
        "rendering": {"frame_enhancement_kind": "preset", "frame_enhancement_custom_chain": ["fxaa"]},
        "unknown": {"value": 0.123456789123456},
    }
    _write(config, JSON.stringify(source, "", true, true))
    var existing: Array[Dictionary] = [{"path": title, "engine": "yuris", "yurisScriptEncoding": "CP936"}]
    Config.reconcile_legacy_settings.call_deferred(existing)
    _expect(not _read(config).text.has("legacy_encoding"), "Library migration is deferred")
    await process_frame
    source.text.legacy_encoding = "GBK"
    _expect(_read(config) == source, "Migration adds only the canonical fallback and preserves all other fields")
    var first := FileAccess.get_file_as_string(config)
    Config.reconcile_legacy_settings(existing)
    _expect(FileAccess.get_file_as_string(config) == first, "Repeated migration leaves an existing fallback untouched")
    var other_catalog := {"yurisScriptEncoding": "CP932"}
    _expect(Config.read(title, "yuris", other_catalog).text.encoding == "GBK", "The portable fallback precedes the old catalog")
    _expect(YURIS.script_encoding({"yurisScriptEncoding": Config.read(title, "yuris").text.encoding}, "UTF8") == "UTF-8",
        "An environment alias still precedes the portable fallback")
    _expect(Config.save(title, "yuris", other_catalog, {"font_file": ""}) == OK and not _read(config).text.has("encoding"),
        "A later font-only edit keeps the encoding at fallback priority")
    _expect(Config.save(title, "yuris", other_catalog, {"encoding": ""}) == OK, "An empty explicit choice can be saved")
    first = FileAccess.get_file_as_string(config)
    Config.reconcile_legacy_settings(existing)
    _expect(Config.read(title, "yuris", other_catalog).text.encoding == "" and FileAccess.get_file_as_string(config) == first,
        "An empty explicit choice suppresses both fallbacks and prevents migration")
    _write(config, '{"text":{"legacy_encoding":12}}')
    Config.reconcile_legacy_settings(existing)
    _expect(Config.read(title, "yuris", other_catalog).text.encoding == "CP932" and FileAccess.get_file_as_string(config) == '{"text":{"legacy_encoding":12}}',
        "An invalid portable fallback is ignored without replacing its stored value")

    var library := _folder(base, "Games")
    var exact := _folder(library, "Imported/RFVP")
    var launch := exact.path_join("game.hcb")
    _write(launch, "test HCB marker")
    var stale := _folder(library, "Same Name")
    var shared := _folder(library, "Shared")
    var impostor := _folder(library, "Invalid UUID")
    var orphan := _folder(library, "No Match")
    _write(shared.path_join("one.hcb"), "one")
    _write(shared.path_join("two.hcb"), "two")
    var catalog: Array[Dictionary] = [
        {"path": launch, "engine": "rfvp", "rfvpEncoding": "UTF8", "cacheLegacyRoots": [IOS_OLD_ROOT + "Imported/RFVP"]},
        {"path": stale, "engine": "systemc", "systemcScriptEncoding": "GBK", "cacheLegacyRoots": [IOS_OLD_ROOT + "Elsewhere/Same Name"]},
        {"path": shared.path_join("one.hcb"), "engine": "rfvp", "rfvpEncoding": "GBK"},
        {"path": shared.path_join("two.hcb"), "engine": "rfvp"},
        {"path": impostor, "engine": "systemc", "systemcScriptEncoding": "GBK", "cacheLegacyRoots": [IOS_OLD_ROOT.replace("11111111-", "xxxxxxxx-") + "Invalid UUID"]},
        {"path": orphan, "engine": "systemc", "systemcScriptEncoding": "GBK", "cacheLegacyRoots": ["/Unrelated/No Match"]},
        {"path": library, "engine": "systemc", "systemcScriptEncoding": "GBK"},
    ]
    Config.reconcile_legacy_settings(catalog, library)
    var rfvp_encoding: String = Config.read(exact, "rfvp").text.encoding
    _expect(rfvp_encoding == "UTF-8", "A valid previous iOS UUID preserves the exact managed relative game root")
    _expect(LaunchEntry.rfvp_encoding({"rfvpEncoding": rfvp_encoding}, "gbk") == "gbk",
        "RFVP keeps the environment above a migrated fallback when selecting saves")
    for root: String in [stale, shared, impostor, orphan, library]:
        _expect(not FileAccess.file_exists(root.path_join("aether_config.json")), "Migration leaves ambiguous roots alone: " + root.get_file())

    var malformed := _folder(base, "Malformed").path_join("aether_config.json")
    var read_only := _folder(base, "Read Only").path_join("aether_config.json")
    var linked := _folder(base, "Linked Target").path_join("aether_config.json")
    var alias_root := base.path_join("Linked Game")
    var linked_config := _folder(base, "Linked Config").path_join("aether_config.json")
    var automatic := _folder(base, "Automatic")
    _write(malformed, '{"text":{"encoding":false}}')
    _write(read_only, "{}")
    var can_set_permissions := FileAccess.set_unix_permissions(read_only, FileAccess.UNIX_READ_OWNER) == OK
    var readonly_probe := FileAccess.open(read_only, FileAccess.READ_WRITE)
    if readonly_probe != null:
        readonly_probe.close()
    var readonly_root := read_only.get_base_dir()
    var older_game := {"path": readonly_root, "name": "Private Game", "systemcScriptEncoding": "CP950"}
    var exported := Config.legacy_export_document(Config.read(readonly_root, "systemc", older_game), older_game, "systemc")
    _expect(exported == {"format": "aether.game-text", "version": 1, "runtime": "systemc", "text": {"legacy_encoding": "BIG5"}},
        "Read-only export contains only the canonical catalog choice and its runtime")
    _expect(FileAccess.get_file_as_string(read_only) == "{}", "Export never changes the source sidecar")
    var explicit := _folder(base, "Explicit")
    var explicit_path := explicit.path_join("aether_config.json")
    for document: String in ['{"text":{"encoding":""}}', '{"text":{"encoding":"GBK"}}', '{"text":{"legacy_encoding":true}}', '{"text":false}', '{broken']:
        _write(explicit_path, document)
        _expect(Config.legacy_export_document(Config.read(explicit, "systemc", older_game), older_game, "systemc").is_empty(),
            "Do not export settings superseded by an explicit encoding or an invalid sidecar")
        _expect(FileAccess.get_file_as_string(explicit_path) == document, "A blocked export leaves the sidecar byte-for-byte intact")
    _write(explicit_path, '{"text":{"legacy_encoding":"CP932"}}')
    exported = Config.legacy_export_document(Config.read(explicit, "systemc", older_game), older_game, "systemc")
    _expect(exported.text.legacy_encoding == "CP932", "A valid portable fallback takes precedence over the older library value")
    for choice: String in ["", "AUTO", "GB18030"]:
        var rfvp_game := {"rfvpEncoding": choice}
        _expect(Config.legacy_export_document(Config.read(readonly_root, "rfvp", rfvp_game), rfvp_game, "rfvp").is_empty(),
            "RFVP exports only supported nonempty legacy choices")
    _write(linked, "{}")
    if OS.get_name() != "Windows":
        _expect(fixture.create_link(linked.get_base_dir(), alias_root) == OK, "Create a linked game root")
        _expect(fixture.create_link(linked, linked_config) == OK, "Create a linked config")
    catalog = [
        {"path": malformed.get_base_dir(), "engine": "systemc", "systemcScriptEncoding": "GB18030"},
        {"path": alias_root, "engine": "systemc", "systemcScriptEncoding": "GB18030"},
        {"path": linked_config.get_base_dir(), "engine": "systemc", "systemcScriptEncoding": "GB18030"},
        {"path": automatic, "engine": "systemc", "systemcScriptEncoding": "AUTO"},
    ]
    if can_set_permissions and readonly_probe == null:
        catalog.append({"path": read_only.get_base_dir(), "engine": "systemc", "systemcScriptEncoding": "GB18030"})
    Config.reconcile_legacy_settings(catalog)
    _expect(FileAccess.get_file_as_string(malformed) == '{"text":{"encoding":false}}', "Bad config stays byte-for-byte intact")
    _expect(FileAccess.get_file_as_string(read_only) == "{}", "Unwritable config stays byte-for-byte intact")
    _expect(FileAccess.get_file_as_string(linked) == "{}", "Migration never follows a linked game or config")
    _expect(not FileAccess.file_exists(automatic.path_join("aether_config.json")), "Legacy AUTO requires no portable choice")
    Config.reconcile_legacy_settings([{"path": automatic, "engine": "systemc", "systemcScriptEncoding": "CP950"}])
    var systemc_encoding: String = Config.read(automatic, "systemc").text.encoding
    _expect(systemc_encoding == "BIG5" and SYSTEMC.script_encoding({"systemcScriptEncoding": systemc_encoding}, "auto") == "AUTO",
        "SystemC legacy aliases are canonicalized but explicit environment AUTO wins")

    fixture = null
    print("LEGACY_GAME_TEXT_CONFIG_OK" if failures == 0 else "LEGACY_GAME_TEXT_CONFIG_FAILED: %d" % failures)
    quit(0 if failures == 0 else 1)
