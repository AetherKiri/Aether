extends SceneTree

const Probe = preload("res://scripts/runtime_regression_probe.gd")
const AudioCapture = preload("res://scripts/probe_audio_capture.gd")

class FailedProbe:
    extends Probe
    func record(event: Dictionary) -> void:
        report.append(event)

func _test_audio_capture() -> void:
    var master := AudioServer.get_bus_index("Master")
    var initial := AudioServer.get_bus_effect_count(master)
    var invalid := FailedProbe.new(null, {"pointer_input": "unknown", "audio_capture": true})
    assert(await invalid.run("fixture-root") == 1)
    assert(invalid.audio_capture == null and invalid.report.size() == 1)
    assert(AudioServer.get_bus_effect_count(master) == initial)

    var host := Node.new()
    var channel := AudioStreamPlayer.new()
    var unrelated := AudioStreamPlayer.new()
    host.add_child(channel)
    host.add_child(unrelated)
    channel.set_meta("runtime_audio_slot", 0)
    AudioServer.add_bus()
    var bus := AudioServer.get_bus_count() - 1
    var name := "TestAudioSlot_%d" % host.get_instance_id()
    AudioServer.set_bus_name(bus, name)
    channel.bus = name
    var panner := AudioEffectPanner.new()
    var reverb := AudioEffectReverb.new()
    AudioServer.add_bus_effect(bus, panner)
    AudioServer.add_bus_effect(bus, reverb)
    var probe := AudioCapture.new()
    probe.start()
    probe.poll(host)
    var sample := probe.snapshot(host)
    assert(sample.buses.has("Master") and sample.buses.has(name))
    assert(sample.players.size() == 1 and sample.players[0].channel == 0)
    assert(not sample.players[0].playing and sample.players[0].length == 0.0)
    assert(AudioServer.get_bus_effect_count(bus) == 3)
    assert(AudioServer.get_bus_effect(bus, 1) is AudioEffectCapture)
    assert(AudioServer.get_bus_effect(bus, 2) == reverb)
    var old_effect := AudioServer.get_bus_effect(bus, 1)
    AudioServer.remove_bus(bus)
    AudioServer.add_bus()
    AudioServer.set_bus_name(bus, name)
    AudioServer.add_bus_effect(bus, panner)
    AudioServer.add_bus_effect(bus, reverb)
    sample = probe.snapshot(host)
    assert(sample.buses[name].above_unity_frames == 0)
    assert(AudioServer.get_bus_effect_count(bus) == 3)
    assert(AudioServer.get_bus_effect(bus, 1) is AudioEffectCapture)
    assert(AudioServer.get_bus_effect(bus, 1) != old_effect)
    assert(AudioServer.get_bus_effect(bus, 2) == reverb)
    probe.close()
    probe.close()
    assert(AudioServer.get_bus_effect_count(bus) == 2)
    assert(AudioServer.get_bus_effect(bus, 0) == panner)
    assert(AudioServer.get_bus_effect(bus, 1) == reverb)
    assert(AudioServer.get_bus_effect_count(master) == initial)
    host.free()
    AudioServer.remove_bus(bus)

class FakePlayer:
    extends RefCounted
    var queries := 0
    var initialized := true

    func is_initialized() -> bool:
        return initialized

    func get_plugin_debug_info() -> String:
        queries += 1
        return '{"vm_status":4}'

    func get_frame_source_size() -> Vector2i:
        return Vector2i(1280, 720)

class FakeHost:
    extends Node
    var player := FakePlayer.new()
    var shell_root := Control.new()
    var home_view := Control.new()
    var game_view := Control.new()
    var viewport := TextureRect.new()
    var shell_route := "library"
    var home_library_mode := "game"
    var game_running := false
    var cached_startup_state := 2
    var active_runtime_kind := "rfvp"
    var render_errors := 0
    var selected_backend := ""
    var selected_game: Dictionary = {}
    var launcher_game_list := "user://aetherkiri_games.json"
    var game_list_writes := 0
    var fail_write := false
    var production_launches := 0
    var eager_initializations := 0
    var probe_startup_ok := true
    var activations := 0

    func _probe_open_game(_config: Dictionary, path: String, _backend: String) -> bool:
        return path == "fixture-root"

    func _activate_probe_game_loop() -> void:
        activations += 1
        game_running = true

    func _prepare_cli_probe_view(_config: Dictionary) -> void:
        game_running = false

    func _game_info_from_path(path: String) -> Dictionary:
        return {"path": path, "name": "fixture"}

    func _save_game_list(games: Array[Dictionary]) -> Error:
        assert(launcher_game_list.ends_with("/probe-library.json"))
        assert(games.size() == 1 and games[0].path == "fixture-root")
        game_list_writes += 1
        return ERR_CANT_CREATE if fail_write else OK

    func _start_selected_game_after_entitlements() -> void:
        production_launches += 1
        player.initialized = true
        game_running = true

    func _probe_wait_startup(_config: Dictionary) -> bool:
        return probe_startup_ok

    func _ensure_player_initialized(_root: String = "", _route: Dictionary = {}) -> bool:
        eager_initializations += 1
        return true

func _test_enhanced_frame() -> void:
    var active := {"active": true, "error": ""}
    var output := Vector2i(1440, 1080)
    assert(Probe.matches_enhanced_frame(active, output, JSON.parse_string("[1440,1080]")))
    assert(not Probe.matches_enhanced_frame({}, output, [1440, 1080]))
    assert(not Probe.matches_enhanced_frame({"enabled": true, "active": false}, output, [1440, 1080]))
    assert(not Probe.matches_enhanced_frame({"active": true, "error": "fallback"}, output, [1440, 1080]))
    assert(not Probe.matches_enhanced_frame(active, output, [1920, 1080]))
    assert(not Probe.matches_enhanced_frame(active, output, ["1440", 1080]))

func _initialize() -> void:
    _test_enhanced_frame()
    await _test_audio_capture()
    var sliders := [
        {"id": "level", "group": 0, "rect": [10, 20, 100, 30]},
        {"id": "level", "group": 1, "rect": [10, 60, 100, 30]},
        {"id": "off", "enabled": false, "rect": [0, 0, 12, 12]},
        {"id": "empty", "rect": [0, 0, 0, 12]},
        {"id": "invalid", "rect": [0, 0, null, 12]},
    ]
    var bgm := {"id": "level", "group": 0}
    assert(Probe.control_point(sliders, bgm) == Vector2(60, 35))
    assert(Probe.control_point(sliders, bgm, 0) == Vector2(11, 35))
    assert(Probe.control_point(sliders, bgm, 1) == Vector2(109, 35))
    assert(Probe.control_point(sliders, bgm, NAN) == Vector2(-1, -1))
    for id in ["level", "missing", "off", "empty", "invalid"]:
        assert(Probe.control_point(sliders, {"id": id}) == Vector2(-1, -1))
    if DisplayServer.get_name() == "headless":
        var small := Window.new()
        assert(Probe.configure_headless_window(small, {}))
        assert(small.content_scale_size == Vector2i(1280, 720))
        assert(small.content_scale_mode == Window.CONTENT_SCALE_MODE_CANVAS_ITEMS)
        assert(Probe.configure_headless_window(small, {"window_size": [800, 600]}))
        assert(not Probe.configure_headless_window(small, {"window_size": [0, 0]}))
        assert(small.content_scale_size == Vector2i(800, 600))
        small.free()
    var saved := {"before": {"dialogue_key": "original", "navigation": {"restore_pending": false}}}
    assert(not Probe.conditions_match({"dialogue_key": "wrong"}, [{"field": "dialogue_key", "same_as": "before.dialogue_key"}], saved))
    assert(Probe.conditions_match({"dialogue_key": "original"}, [{"field": "dialogue_key", "same_as": "before.dialogue_key"}], saved))
    assert(not Probe.conditions_match({}, [{"field": "dialogue_key", "same_as": "missing.dialogue_key"}], saved))
    assert(not Probe.conditions_match({"dialogue_key": "original"}, [{"field": "dialogue_key"}]))
    assert(not Probe.conditions_match({}, [{"field": "dialogue_key", "equals": null}]))
    assert(Probe.conditions_match({"buttons": [{"g": 1, "id": 7, "v": 1, "e": 0}]}, [{"field": "buttons", "contains": {"id": 7, "e": 0}}]))
    assert(not Probe.conditions_match({"buttons": []}, [{"field": "buttons", "contains": {"id": 7}}]))
    assert(Probe.conditions_match({"layers": []}, [{"field": "layers", "not_contains": {"id": 7}}]))
    assert(Probe.conditions_match({"layers": [{"id": 8}]}, [{"field": "layers", "not_contains": {"id": 7}}]))
    assert(not Probe.conditions_match({"layers": [{"id": 7}]}, [{"field": "layers", "not_contains": {"id": 7}}]))
    assert(not Probe.conditions_match({}, [{"field": "layers", "not_contains": {"id": 7}}]))
    assert(not Probe.conditions_match({"layers": "invalid"}, [{"field": "layers", "not_contains": {"id": 7}}]))
    assert(Probe.writable_root({"writable_root": "user://regressions/test-1"}).ends_with("/regressions/test-1"))
    assert(Probe.writable_root({"writable_root": "user://regressions/../../SoftPal"}).is_empty())
    assert(Probe.writable_root({"writable_root": "user://"}).is_empty())
    assert(Probe.writable_root({}).is_empty())
    # A halted VM alone is not a successful exit: the actual library must be
    # visible and the runtime view hidden before the probe accepts teardown.
    var host := FakeHost.new()
    host.shell_root.visible = false
    var probe := Probe.new(host)
    var active: Dictionary = probe.state()
    assert(active.vm_status == 4)
    assert(not active.host.library_visible)
    assert(host.player.queries == 1)
    host.shell_root.visible = true
    host.game_view.visible = false
    host.viewport.visible = false
    host.player.initialized = false
    var exited: Dictionary = probe.state()
    assert(exited.host.library_visible)
    assert(exited.host.route == "library")
    assert(exited.host.library_mode == "game")
    assert(exited.host.frame_texture_cleared)
    assert(not exited.host.engine_initialized)
    assert(exited.host.player_instance_id == active.host.player_instance_id)
    assert(not exited.has("vm_status"))
    assert(host.player.queries == 1) # Never query the destroyed engine.
    assert(await probe.launch_direct("fixture-root"))
    assert(host.activations == 0 and not host.game_running)
    probe.config = {"use_game_loop": true}
    assert(not await probe.launch_direct("missing-root"))
    host.probe_startup_ok = false
    assert(not await probe.launch_direct("fixture-root"))
    assert(host.activations == 0 and not host.game_running)
    host.probe_startup_ok = true
    assert(await probe.launch_direct("fixture-root"))
    assert(host.activations == 1 and host.game_running)
    assert(host.game_list_writes == 0 and host.production_launches == 0)
    host.game_running = false
    probe.config = {"library_game": {"rfvpEncoding": "gbk", "path": "wrong"}}
    assert(not await probe.launch_from_library("fixture-root"))
    assert(host.production_launches == 0 and host.game_list_writes == 0)
    assert(host.launcher_game_list == "user://aetherkiri_games.json")
    probe.config.writable_root = "user://regressions/fixture-%d-%d" % [OS.get_process_id(), Time.get_ticks_usec()]
    var root_dir := Probe.writable_root(probe.config)
    assert(await probe.launch_from_library("fixture-root"))
    assert(host.launcher_game_list == root_dir.path_join("probe-library.json"))
    assert(host.game_list_writes == 1)
    assert(host.production_launches == 1)
    assert(host.eager_initializations == 0) # Never mask the production bug.
    assert(host.selected_game.path == "fixture-root")
    assert(host.selected_game.rfvpEncoding == "gbk")
    assert(probe.host_state().configured_launch_file == "")
    host.selected_game.launchFile = "Selected.hcb"
    assert(probe.host_state().configured_launch_file == "Selected.hcb")
    assert(await probe.launch_from_library("fixture-root"))
    assert(host.game_list_writes == 1)
    host.launcher_game_list = "user://aetherkiri_games.json"
    probe = Probe.new(host, probe.config)
    host.fail_write = true
    assert(not await probe.launch_from_library("fixture-root"))
    assert(not await probe.launch_from_library("fixture-root"))
    assert(host.game_list_writes == 3)
    assert(host.production_launches == 2)
    assert(DirAccess.remove_absolute(root_dir) == OK)
    host.shell_root.free()
    host.home_view.free()
    host.game_view.free()
    host.viewport.free()
    probe = null
    host.free()
    print("Runtime regression probe semantic assertions and save isolation passed")
    quit(0)
