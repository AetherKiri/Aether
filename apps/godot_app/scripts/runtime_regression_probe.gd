extends RefCounted

const ProbeConfig = preload("res://scripts/probe_config.gd")
const FrameMetrics = preload("res://scripts/probe_frame_metrics.gd")
const AudioCapture = preload("res://scripts/probe_audio_capture.gd")

# Explicit opt-in device regression runner. It never saves screenshots and
# writes engine saves only beneath a separate, seeded regression directory.
var app: Node
var config: Dictionary
var snapshots: Dictionary = {}
var frame_regions: Dictionary = {}
var report: Array[Dictionary] = []
var last_state: Dictionary = {}
var seeded_library := ""
var started_ms := Time.get_ticks_msec()
var audio_capture: AudioCapture

func _init(host: Node = null, settings: Dictionary = {}) -> void:
    app = host
    config = settings

static func writable_root(settings: Dictionary) -> String:
    var requested := String(settings.get("writable_root", ""))
    var base := ProjectSettings.globalize_path("user://regressions").simplify_path()
    var resolved := ProjectSettings.globalize_path(requested).simplify_path()
    if not resolved.begins_with(base + "/") or resolved == base:
        return ""
    return resolved

static func field(value: Variant, path: String) -> Variant:
    var current: Variant = value
    for part in path.split("."):
        if current is Dictionary and current.has(part):
            current = current[part]
        elif current is Array and part.is_valid_int() and int(part) >= 0 and int(part) < current.size():
            current = current[int(part)]
        else:
            return null
    return current

static func subset(value: Variant, wanted: Variant) -> bool:
    if wanted is Dictionary:
        if not value is Dictionary:
            return false
        for key in wanted:
            if not value.has(key) or not subset(value[key], wanted[key]):
                return false
        return true
    return value == wanted

static func conditions_match(state: Dictionary, conditions: Array, saved: Dictionary = {}) -> bool:
    for raw in conditions:
        if not raw is Dictionary or not raw.has("field"):
            return false
        var actual: Variant = field(state, String(raw["field"]))
        if actual == null or not (raw.has("equals") or raw.has("not_equals")
                or raw.has("same_as") or raw.has("changed_from")
                or raw.has("contains") or raw.has("not_contains")):
            return false
        if raw.has("equals") and actual != raw["equals"]:
            return false
        if raw.has("not_equals") and actual == raw["not_equals"]:
            return false
        if raw.has("same_as"):
            var reference: Variant = field(saved, String(raw["same_as"]))
            if actual == null or reference == null or actual != reference:
                return false
        if raw.has("changed_from"):
            var reference: Variant = field(saved, String(raw["changed_from"]))
            if actual == null or reference == null or actual == reference:
                return false
        for comparison in ["contains", "not_contains"]:
            if not raw.has(comparison):
                continue
            if not actual is Array:
                return false
            var found := false
            for candidate in actual:
                if subset(candidate, raw[comparison]):
                    found = true
                    break
            if found == (comparison == "not_contains"):
                return false
    return true

func record(event: Dictionary) -> void:
    event["elapsed_ms"] = Time.get_ticks_msec() - started_ms
    report.append(event)
    var line := "runtime_regression " + JSON.stringify(event)
    print(line)
    app._write_probe_marker(line)
    var path := writable_root(config).path_join("regression-result.json")
    var temporary := path + ".tmp"
    var output := FileAccess.open(temporary, FileAccess.WRITE)
    if output != null:
        output.store_string(JSON.stringify({"events": report, "snapshots": snapshots}, "\t"))
        output.close()
        if DirAccess.rename_absolute(temporary, path) != OK:
            push_error("Cannot replace regression result: %s" % path)
    else:
        push_error("Cannot persist regression result: %s" % path)

func host_state() -> Dictionary:
    return {
        "library_visible": app.shell_root.visible and app.home_view.visible
            and not app.game_view.visible and not app.viewport.visible,
        "route": app.shell_route,
        "library_mode": app.home_library_mode,
        "window_mode": int(app.get_window().mode) if app.is_inside_tree() and DisplayServer.has_feature(DisplayServer.FEATURE_SUBWINDOWS) else -1,
        "game_running": app.game_running,
        "frame_texture_cleared": app.viewport.texture == null,
        "engine_initialized": app.player != null and app.player.is_initialized(),
        "engine_host": app.player.get_engine_host()
            if app.player != null and app.player.has_method("get_engine_host") else "",
        "player_instance_id": app.player.get_instance_id() if app.player != null else 0,
        "startup_state": app.cached_startup_state,
        "runtime": app.active_runtime_kind,
        "render_errors": app.render_errors,
        "configured_launch_file": String(app.selected_game.get("launchFile", "")),
    }

func state() -> Dictionary:
    var shell := host_state()
    var inactive: bool = shell.library_visible or not shell.engine_initialized
    var parsed: Dictionary = {}
    if not inactive:
        var diagnostics := JSON.new()
        if diagnostics.parse(String(app.player.get_plugin_debug_info())) == OK and diagnostics.data is Dictionary:
            parsed = diagnostics.data
    if not inactive:
        var frame_size: Vector2i = app.player.get_frame_source_size()
        parsed["probe_frame"] = {"width": frame_size.x, "height": frame_size.y}
    parsed["host"] = shell
    last_state = parsed
    return parsed

func launch_from_library(game_path: String) -> bool:
    # Exercise the production pre-open options and handle-reuse decision.
    # Calling _ensure_player_initialized() here would hide reopen regressions.
    # The normal library launch also writes lastPlayed and session duration.
    # Keep those writes inside the probe even when startup fails partway.
    var root := writable_root(config)
    if root.is_empty() or DirAccess.make_dir_recursive_absolute(root) != OK:
        return false
    var library := root.path_join("probe-library.json")
    app.launcher_game_list = library
    app._prepare_cli_probe_view(config)
    app.selected_backend = ProbeConfig.backend(config)
    var game: Dictionary = app._game_info_from_path(game_path)
    var overrides: Variant = config.get("library_game", {})
    if overrides is Dictionary:
        game.merge(overrides, true)
    game["path"] = game_path
    if seeded_library != library:
        var entries: Array[Dictionary] = [game]
        if app._save_game_list(entries) != OK:
            return false
        seeded_library = library
    app.selected_game = game
    app._start_selected_game_after_entitlements()
    if not app.game_running:
        return false
    return await app._probe_wait_startup(config)

func launch_direct(game_path: String) -> bool:
    if not app._probe_open_game(config, game_path, "AETHERKIRI_PROBE_BACKEND"):
        return false
    if not await app._probe_wait_startup(config):
        return false
    # Manual stepping is the default for deterministic VM checks. A device
    # measuring presented frames needs the regular host tick and input loop.
    if ProbeConfig.bool_value(config, "use_game_loop", false):
        app._activate_probe_game_loop()
    return true

func present_for_readback() -> void:
    app.queue_redraw()
    if OS.get_name() == "macOS":
        # A covered macOS window can keep processing input without another automatic draw.
        await app.get_tree().process_frame
        RenderingServer.force_draw(true)
    else:
        await RenderingServer.frame_post_draw

static func matches_enhanced_frame(status: Dictionary, texture: Vector2i, expected: Variant) -> bool:
    return expected is Array and expected.size() == 2 \
        and typeof(expected[0]) in [TYPE_INT, TYPE_FLOAT] and typeof(expected[1]) in [TYPE_INT, TYPE_FLOAT] \
        and texture.x > 0 and texture.y > 0 \
        and bool(status.get("active", false)) and String(status.get("error", "")).is_empty() \
        and texture.x == expected[0] and texture.y == expected[1]

func check_frame(action: Dictionary, label: String) -> bool:
    if not app.game_running or not app.player.is_initialized() or app.viewport.texture == null:
        record({"event": "failed", "label": label, "reason": "game frame unavailable", "state": state()})
        return false
    # Read the actual Godot output after presentation as well as the provider
    # pixels. Only numerical evidence and hashes are saved, never images.
    await present_for_readback()
    var frame: Dictionary = app.player.read_frame_rgba()
    var frame_source := str(action.get("frame_source", "provider"))
    var media: Dictionary = {}
    if frame_source == "movie":
        media = app.player.media_get_state()
        var movie_texture: Texture2D = app.player.media_update_texture()
        if not bool(media.get("has_video", false)) or int(media.get("frame_serial", 0)) <= 0 or movie_texture == null:
            record({"event": "failed", "label": label, "reason": "decoded movie frame unavailable", "media": media})
            return false
        var movie_image: Image = movie_texture.get_image()
        if movie_image == null or movie_image.is_empty():
            record({"event": "failed", "label": label, "reason": "decoded movie pixels unavailable"})
            return false
        movie_image.convert(Image.FORMAT_RGBA8)
        frame = {"width": movie_image.get_width(), "height": movie_image.get_height(),
            "frame_serial": media.frame_serial, "rgba": movie_image.get_data()}
    elif frame_source != "provider":
        record({"event": "failed", "label": label, "reason": "unknown frame_source"})
        return false
    var image: Image = app.get_viewport().get_texture().get_image()
    if image == null or image.is_empty():
        record({"event": "failed", "label": label, "reason": "presentation unavailable"})
        return false
    var source_stats: Dictionary = app._frame_stats(frame)
    var presented_stats: Dictionary = app._image_stats(image)
    var minimum := float(action.get("min_visible_ratio", 0.1))
    var source_ratio := float(source_stats.visible) / maxf(1.0, float(source_stats.sampled))
    var presented_ratio := float(presented_stats.visible) / maxf(1.0, float(presented_stats.sampled))
    var hash := HashingContext.new()
    hash.start(HashingContext.HASH_SHA256)
    hash.update(frame.get("rgba", PackedByteArray()))
    var evidence := {
        "event": "frame", "label": label,
        "width": frame.get("width", 0), "height": frame.get("height", 0),
        "serial": frame.get("frame_serial", 0),
        "source": source_stats, "presented": presented_stats,
        "source_visible_ratio": source_ratio, "presented_visible_ratio": presented_ratio,
        "source_sha256": hash.finish().hex_encode(),
        "frame_source": frame_source, "media": media,
        "renderer": app.player.get_renderer_info(), "state": state(),
    }
    if action.has("enhanced_size"):
        var status: Dictionary = app.player.get_frame_enhancement_status() \
            if frame_source == "provider" and app.player.has_method("get_frame_enhancement_status") else {}
        var texture_size := Vector2i(app.viewport.texture.get_size()) if app.viewport.texture != null else Vector2i.ZERO
        evidence["enhancement"] = {
            "active": status.get("active", false), "mode": status.get("mode", ""),
            "error": status.get("error", ""), "texture_size": [texture_size.x, texture_size.y],
        }
        if not matches_enhanced_frame(status, texture_size, action.enhanced_size):
            evidence["event"] = "failed"
            evidence["reason"] = "expected active frame enhancement at %s" % str(action.enhanced_size)
            record(evidence)
            return false
    record(evidence)
    if int(frame.get("width", 0)) <= 0 or int(frame.get("height", 0)) <= 0 or source_ratio < minimum or presented_ratio < minimum:
        record({"event": "failed", "label": label, "reason": "empty or black frame"})
        return false
    return true

func region_digest(image: Image, rect: Rect2i) -> String:
    var hash := HashingContext.new()
    hash.start(HashingContext.HASH_SHA256)
    hash.update(image.get_region(rect).get_data())
    return hash.finish().hex_encode()

func watch_frame_region(action: Dictionary, label: String) -> bool:
    var diagnostics: CanvasLayer = app.perf_layer
    var visible := diagnostics.visible
    diagnostics.visible = false
    var passed := await sample_frame_region(action, label)
    diagnostics.visible = visible
    return passed

func sample_frame_region(action: Dictionary, label: String) -> bool:
    var frames := int(action.get("frames", 1))
    var same := String(action.get("matches", ""))
    var different := String(action.get("differs_from", ""))
    var reference := same if not same.is_empty() else different
    var expected: Dictionary = frame_regions.get(reference, {})
    var coords: Array = action.get("rect", expected.get("rect", []))
    if frames < 1 or frames > 240 or coords.size() != 4 or (not reference.is_empty() and expected.is_empty()) or (not same.is_empty() and not different.is_empty()):
        record({"event": "failed", "label": label, "reason": "invalid frame region or reference"})
        return false
    var region := Rect2i(int(coords[0]), int(coords[1]), int(coords[2]), int(coords[3]))
    var measured := {}
    for i in range(frames):
        await present_for_readback()
        if not app.game_running or app.viewport.texture == null:
            record({"event": "failed", "label": label, "reason": "presentation unavailable", "frame": i})
            return false
        var frame: Dictionary = app.player.read_frame_rgba()
        var size := Vector2i(int(frame.get("width", 0)), int(frame.get("height", 0)))
        var output: Image = app.get_viewport().get_texture().get_image()
        if not region.has_area() or not Rect2i(Vector2i.ZERO, size).encloses(region) or output == null or output.is_empty():
            record({"event": "failed", "label": label, "reason": "frame region outside the image", "frame": i})
            return false
        var source := Image.create_from_data(size.x, size.y, false, Image.FORMAT_RGBA8, frame.rgba)
        var scale: Vector2 = Vector2(output.get_size()) / app.get_viewport().get_visible_rect().size
        var first: Vector2 = app._map_surface_point_to_viewport(Vector2(region.position)) * scale
        var last: Vector2 = app._map_surface_point_to_viewport(Vector2(region.end)) * scale
        var presented := Rect2i(Vector2i(first.floor()), Vector2i(last.ceil()) - Vector2i(first.floor()))
        if not presented.has_area() or not Rect2i(Vector2i.ZERO, output.get_size()).encloses(presented):
            record({"event": "failed", "label": label, "reason": "frame region outside the viewport", "frame": i})
            return false
        measured = {"rect": coords, "source": region_digest(source, region),
            "presented": region_digest(output, presented), "viewport_rect":
            [presented.position.x, presented.position.y, presented.size.x, presented.size.y],
            "viewport_size": [output.get_width(), output.get_height()]}
        if not reference.is_empty():
            var source_matches: bool = measured.source == expected.source
            var presented_matches: bool = measured.presented == expected.presented
            if source_matches != different.is_empty() or presented_matches != different.is_empty():
                record({"event": "failed", "label": label, "reason": "frame region comparison",
                    "frame": i, "reference": reference, "observed": measured})
                return false
    frame_regions[label] = measured
    record({"event": "frame_region", "label": label, "frames": frames, "last": measured})
    return true

func advance(frames: int) -> bool:
    for i in range(maxi(1, frames)):
        # Once a natural exit has returned to the shell, the engine handle is
        # destroyed. Keep observing the UI without ticking that closed handle.
        if bool(host_state().library_visible) or app.game_running:
            await app.get_tree().process_frame
        elif not await app._probe_advance(1):
            return false
        if audio_capture != null:
            audio_capture.poll(app.player)
    return true

func measure_frame_pacing(action: Dictionary, label: String) -> bool:
    # A static title can stop submitting frames entirely in low processor mode.
    # Continuous-presentation probes request every VSync. Restore the normal
    # policy for subsequent idle measurements and on every failure path.
    var passive := OS.low_processor_usage_mode
    if action.get("continuous_presentation", false) and action.get("presented", false):
        OS.low_processor_usage_mode = false
    var passed := await _sample_frame_pacing(action, label)
    OS.low_processor_usage_mode = passive
    return passed

func _sample_frame_pacing(action: Dictionary, label: String) -> bool:
    var frames := int(action.get("frames", 180))
    var target := float(action.get("minimum_fps", 30))
    if not app.game_running or frames < 2 or frames > 3600 or not is_finite(target) or target <= 0:
        record({"event": "failed", "label": label, "reason": "invalid frame pacing sample"})
        return false
    var inputs := {}
    for event in action.get("key_events", []):
        if not event is Dictionary or not event.has("frame") or not event.has("pressed") or int(event.get("key_code", 0)) <= 0:
            record({"event": "failed", "label": label, "reason": "invalid frame pacing key event"})
            return false
        var frame := int(event.frame)
        if frame < 0 or frame >= frames:
            record({"event": "failed", "label": label, "reason": "frame pacing key event outside sample"})
            return false
        if not inputs.has(frame):
            inputs[frame] = []
        inputs[frame].append(event)
    for event in action.get("control_clicks", []):
        if not event is Dictionary or str(event.get("control", "")).is_empty():
            record({"event": "failed", "label": label, "reason": "invalid frame pacing click"})
            return false
        var frame := int(event.get("frame", -1))
        if frame < 0 or frame >= frames:
            record({"event": "failed", "label": label, "reason": "frame pacing click outside sample"})
            return false
        if not inputs.has(frame):
            inputs[frame] = []
        inputs[frame].append(event)
    var surface: Vector2i = app.player.get_frame_source_size()
    for event in action.get("pointer_events", []):
        if not event is Dictionary or not event.has_all(["frame", "x", "y", "pressed"]):
            record({"event": "failed", "label": label, "reason": "invalid frame pacing pointer event"})
            return false
        var frame := int(event.frame)
        var pos := Vector2(float(event.x), float(event.y))
        if frame < 0 or frame >= frames or not Rect2(Vector2.ZERO, surface).has_point(pos) or int(event.get("button_index", 0)) not in [0, 1, 2]:
            record({"event": "failed", "label": label, "reason": "frame pacing pointer outside sample"})
            return false
        if not inputs.has(frame):
            inputs[frame] = []
        inputs[frame].append(event)
    var initial_state := state()
    var source_serial: Variant = initial_state.get("frame_serial", initial_state.get("serial"))
    var intervals := []
    intervals.resize(frames)
    # A continuous presentation run includes static holds by explicitly asking
    # the compositor to present. Passive runs leave idle rendering untouched.
    var continuous := bool(action.get("continuous_presentation", false))
    if continuous and not action.get("presented", false):
        record({"event": "failed", "label": label, "reason": "continuous presentation requires presented samples"})
        return false
    var sample_signal: Signal = RenderingServer.frame_post_draw if action.get("presented", false) else app.get_tree().process_frame
    if continuous:
        app.queue_redraw()
    await sample_signal
    var presented_before := Engine.get_frames_drawn()
    var overruns := []
    var started := Time.get_unix_time_from_system()
    var previous := Time.get_ticks_usec()
    for i in range(frames):
        if inputs.has(i):
            for event in inputs[i]:
                if event.has("x"):
                    var kind: int = app.POINTER_DOWN if event.pressed else app.POINTER_UP
                    if app.player.send_pointer_event(kind, 0, event.x, event.y, 0, 0, int(event.get("button_index", 0))) != app.ENGINE_RESULT_OK:
                        record({"event": "failed", "label": label, "reason": "frame pacing pointer rejected"})
                        return false
                    continue
                if event.has("control"):
                    var hit := false
                    for control in state().get("controls", []):
                        if control.get("action") != event.control or not control.get("enabled", true):
                            continue
                        var x := float(control.x) + float(control.w) * 0.5
                        var y := float(control.y) + float(control.h) * 0.5
                        hit = app.player.send_pointer_event(app.POINTER_DOWN, 0, x, y, 0, 0, 0) == app.ENGINE_RESULT_OK
                        hit = hit and app.player.send_pointer_event(app.POINTER_UP, 0, x, y, 0, 0, 0) == app.ENGINE_RESULT_OK
                        break
                    if not hit:
                        record({"event": "failed", "label": label, "reason": "unavailable frame pacing control", "control": event.control})
                        return false
                    continue
                if app.player.send_key_event(bool(event.pressed), int(event.key_code), 0, 0) != app.ENGINE_RESULT_OK:
                    record({"event": "failed", "label": label, "reason": "frame pacing key event rejected"})
                    return false
        if continuous:
            app.queue_redraw()
        await sample_signal
        if audio_capture != null:
            audio_capture.poll(app.player)
        var now := Time.get_ticks_usec()
        intervals[i] = (now - previous) / 1000.0
        if intervals[i] > 1000.0 / target and overruns.size() < 32:
            overruns.append({"frame": i, "interval_ms": intervals[i],
                "focused": app.get_window().has_focus(), "tick_ms": app.last_tick_ms,
                "texture_update_ms": app.last_update_ms, "process_ms": app.last_process_ms,
                "unix_time": Time.get_unix_time_from_system()})
        previous = now
    var ended := Time.get_unix_time_from_system()
    var metrics := FrameMetrics.summarize(intervals, target)
    if action.get("record_frame_intervals", false):
        metrics["frame_intervals_ms"] = intervals
    metrics["continuous_presentation"] = continuous
    metrics["audio_capture"] = audio_capture != null
    metrics["focused_at_sample_end"] = app.get_window().has_focus()
    metrics["presented_frames"] = Engine.get_frames_drawn() - presented_before
    metrics["over_budget_samples"] = overruns
    var final_state := state()
    var final_serial: Variant = final_state.get("frame_serial", final_state.get("serial"))
    if source_serial != null and final_serial != null:
        metrics["source_frames"] = int(final_serial) - int(source_serial)
    record({"event": "frame_pacing", "label": label, "metrics": metrics,
        "start_unix": started, "end_unix": ended, "pid": OS.get_process_id()})
    if not app.game_running or (action.has("minimum_fps") and not metrics.meets_frame_budget):
        record({"event": "failed", "label": label, "reason": "frame pacing target missed or playback ended"})
        return false
    return true

func wait_for(conditions: Array, timeout_ms: int, stable_frames: int = 1, alternatives: Array = []) -> bool:
    var deadline := Time.get_ticks_msec() + maxi(1, timeout_ms)
    var matching_frames := 0
    while Time.get_ticks_msec() < deadline:
        var current := state()
        var matched := conditions_match(current, conditions, snapshots)
        if not alternatives.is_empty():
            matched = false
            for candidate in alternatives:
                if candidate is Array and conditions_match(current, candidate, snapshots):
                    matched = true
                    break
        if matched:
            matching_frames += 1
            if matching_frames >= maxi(1, stable_frames):
                return true
        else:
            matching_frames = 0
        if not await advance(1):
            return false
    return false

# Resolve a live hit rectangle, including the selected tab or slider group.
# Do not silently click the first of several controls with the same name.
static func control_point(controls: Array, selector: Variant, fraction: float = 0.5) -> Vector2:
    var missing := Vector2(-1, -1)
    if not selector is Dictionary or not selector.has("id") or not is_finite(fraction) or fraction < 0 or fraction > 1:
        return missing
    var found := missing
    for control in controls:
        if not subset(control, selector) or not control.get("enabled", true) or not control.get("visible", true):
            continue
        var bounds: Variant = control.get("rect")
        if found != missing or not bounds is Array or bounds.size() != 4:
            return missing
        for v in bounds:
            if typeof(v) not in [TYPE_INT, TYPE_FLOAT] or not is_finite(float(v)):
                return missing
        var rect := Rect2(bounds[0], bounds[1], bounds[2], bounds[3])
        if not rect.has_area():
            return missing
        var inset := minf(1.0, rect.size.x * 0.5)
        found = rect.get_center()
        found.x = rect.position.x + clampf(rect.size.x * fraction, inset, rect.size.x - inset)
    return found

func point(action: Dictionary) -> Vector2:
    if action.has("runtime_control"):
        return control_point(state().get("controls", []), action.runtime_control, float(action.get("fraction_x", 0.5)))
    if action.has("button"):
        var buttons: Variant = state().get("buttons", [])
        for button in buttons:
            if subset(button, action["button"]) and int(button.get("v", 0)) == 1 and int(button.get("e", 0)) == 1 and int(button.get("draw_visible", 1)) == 1:
                var pos := Vector2(float(button.get("draw_x", button.get("x", 0))) + float(button.get("w", 0)) * 0.5,
                    float(button.get("draw_y", button.get("y", 0))) + float(button.get("h", 0)) * 0.5)
                var frame: Vector2i = app.player.get_frame_source_size()
                if pos.x >= 0 and pos.y >= 0 and pos.x < frame.x and pos.y < frame.y:
                    return pos
        return Vector2(-1, -1)
    if action.has("point_from"):
        var rect: Variant = field(snapshots, String(action["point_from"]))
        if rect is Dictionary and float(rect.get("w", 0)) > 0 and float(rect.get("h", 0)) > 0:
            return Vector2(float(rect["x"]) + float(rect["w"]) * 0.5, float(rect["y"]) + float(rect["h"]) * 0.5)
        return Vector2(-1, -1)
    return Vector2(float(action.get("x", -1)), float(action.get("y", -1)))

func tap(action: Dictionary, label: String) -> bool:
    if int(action.get("button_index", 0)) != 0 or int(action.get("touch_index", 0)) < 0:
        record({"event": "failed", "label": label, "reason": "invalid touch button or index"})
        return false
    var source := point(action)
    var frame: Vector2i = app.player.get_frame_source_size()
    if source.x < 0 or source.y < 0 or source.x >= frame.x or source.y >= frame.y or app.viewport.texture == null:
        record({"event": "failed", "label": label, "reason": "missing touch target", "state": state()})
        return false
    # Enter the same handler as real ScreenTouch events, including the
    # viewport-to-game transform, gesture classification and delayed release.
    var position: Vector2 = app._map_surface_point_to_viewport(source)
    var mapped: Vector2 = app._map_viewport_point(position)
    if mapped.distance_to(source) > 1.0:
        record({"event": "failed", "label": label, "reason": "touch coordinate round trip", "source": [source.x, source.y], "mapped": [mapped.x, mapped.y]})
        return false
    var forwarded := int(app.input_total_forwarded)
    var failed := int(app.input_total_send_failed)
    var pointer_id := int(action.get("touch_index", 0))
    var event := InputEventScreenTouch.new()
    event.index = pointer_id
    event.position = position
    event.pressed = true
    if not app._handle_game_pointer_event(event):
        record({"event": "failed", "label": label, "reason": "touch press not handled"})
        return false
    if int(action.get("hold_frames", 1)) > 0 and not await advance(int(action.get("hold_frames", 1))):
        return false
    event = InputEventScreenTouch.new()
    event.index = pointer_id
    event.position = position
    event.pressed = false
    if not app._handle_game_pointer_event(event):
        record({"event": "failed", "label": label, "reason": "touch release not handled"})
        return false
    var deadline := Time.get_ticks_msec() + 1000
    while app.pending_touch_index == pointer_id or app.delayed_touch_releases.has(pointer_id):
        if Time.get_ticks_msec() >= deadline:
            record({"event": "failed", "label": label, "reason": "touch release timeout"})
            return false
        if not await advance(1):
            return false
    var sent := int(app.input_total_forwarded) - forwarded
    if sent < 3 or int(app.input_total_send_failed) != failed:
        record({"event": "failed", "label": label, "reason": "touch not forwarded", "forwarded": sent, "state": state()})
        return false
    record({"event": "input", "label": label, "kind": "touch", "source": [source.x, source.y], "viewport": [position.x, position.y], "forwarded": sent})
    return true

func two_finger_tap(action: Dictionary, label: String) -> bool:
    var source := point(action)
    var frame: Vector2i = app.player.get_frame_source_size()
    if source.x < 0 or source.y < 0 or source.x >= frame.x or source.y >= frame.y or app.viewport.texture == null:
        record({"event": "failed", "label": label, "reason": "missing gesture target"})
        return false
    var position: Vector2 = app._map_surface_point_to_viewport(source)
    var mapped: Vector2 = app._map_viewport_point(position)
    if mapped.distance_to(source) > 1.0:
        record({"event": "failed", "label": label, "reason": "gesture coordinate round trip"})
        return false
    var forwarded := int(app.input_total_forwarded)
    var failed := int(app.input_total_send_failed)
    # Both contacts arrive before a frame can flush the pending primary tap.
    # The real gesture handler chooses the secondary button and cancels the
    # contacts; injecting a native right-click here would bypass that code.
    for pressed in [true, false]:
        for index in [0, 1]:
            var event := InputEventScreenTouch.new()
            event.index = index
            event.position = position
            event.pressed = pressed
            if not app._handle_game_pointer_event(event):
                record({"event": "failed", "label": label, "reason": "gesture not handled"})
                return false
    var sent := int(app.input_total_forwarded) - forwarded
    if sent < 3 or int(app.input_total_send_failed) != failed:
        record({"event": "failed", "label": label, "reason": "gesture not forwarded", "forwarded": sent})
        return false
    record({"event": "input", "label": label, "kind": "two_finger_tap", "source": [source.x, source.y], "forwarded": sent})
    return true

func prepare_virtual_mouse() -> bool:
    app._sync_game_virtual_controls()
    var controls = app.game_virtual_controls
    if controls == null or not controls.visible or not app._can_forward_virtual_controls_input():
        return false
    if not controls.is_panel_open():
        if not controls.is_menu_open():
            controls.menu_button.emit_signal("pressed")
        controls.virtual_controls_button.emit_signal("pressed")
    controls.set_input_mode(controls.INPUT_MODE_MOUSE)
    return controls.is_panel_open() and controls.input_mode_button.text == "Mode: Mouse"

func virtual_key(action: Dictionary, label: String) -> bool:
    if not prepare_virtual_mouse():
        record({"event": "failed", "label": label, "reason": "virtual controls unavailable"})
        return false
    var control: Variant = app.game_virtual_controls.get(String(action.get("control", "escape_button")))
    if not control is Button or not control.visible or control.disabled:
        record({"event": "failed", "label": label, "reason": "missing virtual key"})
        return false
    var before := int(app.input_total_forwarded)
    var errors := int(app.input_total_send_failed)
    control.emit_signal("button_down")
    var pressed: bool = app.input_total_forwarded == before + 1 and app.input_total_send_failed == errors
    var advanced: bool = pressed and await advance(int(action.get("hold_frames", 3)))
    before = int(app.input_total_forwarded)
    control.emit_signal("button_up")
    # Closing the game or dismissing the panel during the hold releases
    # captured keys before the explicit button-up.
    var released: bool = app.input_total_forwarded == before + 1 or not app.game_running \
        or not app.game_virtual_controls.is_panel_open()
    if not advanced or not released or app.input_total_send_failed != errors:
        record({"event": "failed", "label": label, "reason": "virtual key not forwarded"})
        return false
    record({"event": "input", "label": label, "kind": "virtual_key", "control": control.name})
    return true

func virtual_mouse_click(action: Dictionary, label: String) -> bool:
    if int(action.get("button_index", 0)) != 0 or not prepare_virtual_mouse():
        record({"event": "failed", "label": label, "reason": "virtual mouse unavailable"})
        return false
    var controls = app.game_virtual_controls
    var source := point(action)
    var frame: Vector2i = app.player.get_frame_source_size()
    var target: Vector2 = app._map_surface_point_to_viewport(source)
    if source.x < 0 or source.y < 0 or source.x >= frame.x or source.y >= frame.y \
            or app._map_viewport_point(target).distance_to(source) > 1.0:
        record({"event": "failed", "label": label, "reason": "invalid virtual mouse target"})
        return false
    # Use the real Mouse-mode trackpad recognizer. A finger's position is
    # separate from the cursor hotspot; no native click is injected here.
    var safe: Rect2 = controls._safe_rect
    var touchpad := Vector2(-1, -1)
    for y in [0.28, 0.42, 0.58]:
        for x in [0.55, 0.45, 0.65]:
            var candidate := safe.position + safe.size * Vector2(x, y)
            if not controls._visible_interactive_control_at(candidate) and not controls._dpad_contains_point(candidate):
                touchpad = candidate
                break
        if touchpad.x >= 0:
            break
    if touchpad.x < 0:
        record({"event": "failed", "label": label, "reason": "no virtual trackpad area"})
        return false
    var edges: Array[Dictionary] = []
    var observe := func(pressed: bool, button: int, modifiers: int, position: Vector2):
        edges.append({"pressed": pressed, "button": button, "modifiers": modifiers,
            "position": [position.x, position.y], "frame": Engine.get_process_frames()})
    controls.pointer_button_requested.connect(observe)
    var forwarded := int(app.input_total_forwarded)
    var failed := int(app.input_total_send_failed)
    var drags := 0
    while controls.cursor_screen_position().distance_to(target) > 1.0 and drags < 32:
        var delta: Vector2 = target - controls.cursor_screen_position()
        var room: Vector2 = Vector2(minf(touchpad.x - safe.position.x, safe.end.x - touchpad.x),
            minf(touchpad.y - safe.position.y, safe.end.y - touchpad.y)) * 0.8
        delta = delta.limit_length(minf(room.x, room.y))
        var down := InputEventScreenTouch.new()
        down.index = 40
        down.position = touchpad
        down.pressed = true
        var handled: bool = controls.routes_pointer(down)
        # Crossing the drag threshold also prevents a tiny final movement
        # from being mistaken for another trackpad tap.
        for movement in [delta.normalized() * maxf(delta.length(), 12.0), delta]:
            var drag := InputEventScreenDrag.new()
            drag.index = down.index
            drag.position = touchpad + movement
            handled = controls.routes_pointer(drag) and handled
        var up := InputEventScreenTouch.new()
        up.index = down.index
        up.position = touchpad + delta
        up.pressed = false
        handled = controls.routes_pointer(up) and handled
        drags += 1
        if not handled or not edges.is_empty() or not await advance(1):
            break
    var positioned: bool = controls.cursor_screen_position().distance_to(target) <= 1.0
    var handled := false
    if positioned and edges.is_empty():
        var down := InputEventScreenTouch.new()
        down.index = 41
        down.position = touchpad
        down.pressed = true
        handled = controls.routes_pointer(down)
        if int(action.get("hold_frames", 3)) > 0:
            handled = await advance(int(action.get("hold_frames", 3))) and handled
        var up := InputEventScreenTouch.new()
        up.index = down.index
        up.position = touchpad
        up.pressed = false
        handled = controls.routes_pointer(up) and handled
    controls.pointer_button_requested.disconnect(observe)
    var sent := int(app.input_total_forwarded) - forwarded
    var valid_edges: bool = edges.size() == 2 and edges[0].pressed and not edges[1].pressed \
        and edges[0].button == 0 and edges[1].button == 0 and edges[0].frame == edges[1].frame
    if not positioned or not handled or not valid_edges or sent < 2 or int(app.input_total_send_failed) != failed:
        record({"event": "failed", "label": label, "reason": "virtual mouse gesture not forwarded",
            "positioned": positioned, "edges": edges, "forwarded": sent, "state": state()})
        return false
    record({"event": "input", "label": label, "kind": "virtual_mouse", "mode": controls.input_mode_button.text,
        "source": [source.x, source.y], "viewport": [target.x, target.y],
        "touchpad": [touchpad.x, touchpad.y], "drags": drags, "edges": edges, "forwarded": sent})
    return true

static func configure_headless_window(window: Window, settings: Dictionary) -> bool:
    # The headless driver ignores window_set_size(). Its 64 px dummy viewport
    # otherwise puts the floating menu on top of common in-game hit targets.
    if DisplayServer.get_name() != "headless":
        return false
    var requested := ProbeConfig.window_size(settings)
    if requested.x <= 0 or requested.y <= 0:
        return false
    window.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
    window.content_scale_size = requested
    window.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_IGNORE
    return true

func run(game_path: String) -> int:
    if ProbeConfig.bool_value(config, "audio_capture", false):
        audio_capture = AudioCapture.new()
        audio_capture.start()
    var result := await _run_steps(game_path)
    if audio_capture != null:
        audio_capture.close()
        audio_capture = null
    return result

func _run_steps(game_path: String) -> int:
    var pointer_input := String(config.get("pointer_input", "mouse"))
    if pointer_input not in ["mouse", "touch", "virtual_mouse"]:
        record({"event": "failed", "reason": "invalid pointer_input"})
        return 1
    var launch_mode := String(config.get("launch_mode", "probe"))
    if launch_mode not in ["probe", "library"]:
        record({"event": "failed", "reason": "invalid launch_mode"})
        return 1
    if configure_headless_window(app.get_window(), config):
        await app.get_tree().process_frame
    record({"event": "start", "name": config.get("name", "regression"), "screenshots": false, "pointer_input": pointer_input, "launch_mode": launch_mode})
    var opened := false
    if launch_mode == "library":
        opened = await launch_from_library(game_path)
    else:
        opened = await launch_direct(game_path)
    if not opened:
        record({"event": "failed", "reason": "startup", "error": app.player.get_last_error()})
        return 1
    for raw in config.get("steps", []):
        if not raw is Dictionary:
            record({"event": "failed", "reason": "invalid step"})
            return 1
        var action: Dictionary = raw
        var label := String(action.get("label", action.get("type", "wait")))
        var kind := String(action.get("type", "wait"))
        if action.has("when") and not conditions_match(state(), action["when"], snapshots):
            record({"event": "step_skipped", "label": label})
            continue
        record({"event": "step_start", "label": label})
        if kind == "reopen":
            if not bool(host_state().library_visible):
                record({"event": "failed", "label": label, "reason": "library is not visible", "state": state()})
                return 1
            if launch_mode == "library":
                opened = await launch_from_library(game_path)
            else:
                app._prepare_cli_probe_view(config)
                opened = app._ensure_player_initialized() and await launch_direct(game_path)
            if not opened:
                record({"event": "failed", "label": label, "reason": "reopen", "error": app.player.get_last_error()})
                return 1
        elif kind == "exit_to_library":
            app._exit_game_for_go_back()
        elif kind == "native_dialog":
            var dialog: RefCounted = app.runtime_form_dialog
            var result_id := String(action.get("submit", "1"))
            if dialog == null or not dialog.buttons.has(result_id) or not dialog.set_values(action.get("values", {})):
                record({"event": "failed", "label": label, "reason": "native dialog controls unavailable"})
                return 1
            if bool(action.get("cancel_key", false)):
                var cancel_event := InputEventKey.new()
                cancel_event.keycode = KEY_ESCAPE
                cancel_event.pressed = true
                app._input(cancel_event)
            else:
                dialog.buttons[result_id].pressed.emit()
        elif kind == "frame":
            if not await check_frame(action, label):
                return 1
        elif kind == "frame_pacing":
            if not await measure_frame_pacing(action, label):
                return 1
        elif kind == "frame_region":
            if not await watch_frame_region(action, label):
                return 1
        elif kind == "wait":
            if not await wait_for(action.get("until", []), int(action.get("timeout_ms", 15000)), int(action.get("stable_frames", 3)), action.get("until_any", [])):
                record({"event": "failed", "label": label, "reason": "timeout", "state": last_state, "error": app.player.get_last_error()})
                return 2
        elif kind == "snapshot":
            snapshots[label] = state().duplicate(true)
            if audio_capture != null:
                snapshots[label]["probe_audio"] = audio_capture.snapshot(app.player)
            record({"event": "snapshot", "label": label, "state": snapshots[label]})
        elif kind == "virtual_mouse_click" or (kind == "click" and pointer_input == "virtual_mouse"):
            if not await virtual_mouse_click(action, label):
                return 1
        elif kind == "virtual_key":
            if not await virtual_key(action, label):
                return 1
        elif kind == "tap" or (kind == "click" and pointer_input == "touch"):
            if not await tap(action, label):
                return 1
        elif kind == "two_finger_tap":
            if not two_finger_tap(action, label):
                return 1
        elif kind == "pan" or kind == "wheel":
            var source := point(action)
            var size: Vector2i = app.player.get_frame_source_size()
            if not Rect2(Vector2.ZERO, Vector2(size)).has_point(source):
                record({"event": "failed", "label": label, "reason": "missing scroll target"})
                return 1
            var position: Vector2 = app._map_surface_point_to_viewport(source)
            var forwarded := int(app.input_total_forwarded)
            var dy := float(action.get("dy", 1.0))
            if kind == "pan":
                var pan := InputEventPanGesture.new()
                pan.position = position
                pan.delta = Vector2(float(action.get("dx", 0.0)), dy)
                app._input(pan)
            else:
                var wheel := InputEventMouseButton.new()
                wheel.position = position
                wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN if dy > 0.0 else MOUSE_BUTTON_WHEEL_UP
                wheel.factor = absf(dy)
                wheel.pressed = true
                app._input(wheel)
                wheel.pressed = false
                app._input(wheel)
            if int(app.input_total_forwarded) != forwarded + 1:
                record({"event": "failed", "label": label, "reason": "expected one forwarded scroll"})
                return 1
        elif kind == "desktop_click":
            var source := point(action)
            var size: Vector2i = app.player.get_frame_source_size()
            if not Rect2(Vector2.ZERO, Vector2(size)).has_point(source):
                record({"event": "failed", "label": label, "reason": "missing desktop target"})
                return 1
            var mouse := InputEventMouseButton.new()
            mouse.position = app._map_surface_point_to_viewport(source)
            mouse.button_index = MOUSE_BUTTON_RIGHT if action.get("secondary", false) else MOUSE_BUTTON_LEFT
            var forwarded := int(app.input_total_forwarded)
            mouse.pressed = true
            app._input(mouse)
            if not await advance(1):
                return 1
            mouse.pressed = false
            app._input(mouse)
            if int(app.input_total_forwarded) != forwarded + 2:
                record({"event": "failed", "label": label, "reason": "desktop press/release did not reach the player"})
                return 1
        elif kind == "move":
            var pos := point(action)
            app.player.send_pointer_event(app.POINTER_MOVE, 0, pos.x, pos.y, 0.0, 0.0, 0)
        elif kind == "click":
            var pos := point(action)
            if pos.x < 0 or pos.y < 0:
                record({"event": "failed", "label": label, "reason": "missing click target", "state": state()})
                return 1
            app.player.send_pointer_event(app.POINTER_MOVE, 0, pos.x, pos.y, 0.0, 0.0, 0)
            if not await advance(1):
                return 1
            var result: int = app.player.send_pointer_event(app.POINTER_DOWN, 0, pos.x, pos.y, 0.0, 0.0, int(action.get("button_index", 0)))
            if result != app.ENGINE_RESULT_OK:
                record({"event": "failed", "label": label, "reason": "input rejected", "error": app.player.get_last_error()})
                return 1
            if int(action.get("hold_frames", 3)) > 0 and not await advance(int(action.get("hold_frames", 3))):
                return 1
            result = app.player.send_pointer_event(app.POINTER_UP, 0, pos.x, pos.y, 0.0, 0.0, int(action.get("button_index", 0)))
            if result != app.ENGINE_RESULT_OK:
                record({"event": "failed", "label": label, "reason": "pointer release rejected", "error": app.player.get_last_error()})
                return 1
        elif kind == "key_state":
            app.player.send_key_event(bool(action.get("pressed", false)), int(action.get("key_code", 0)), 0, 0)
        elif kind == "drag":
            var source := point(action)
            var target := Vector2(float(action.get("to_x", source.x)), float(action.get("to_y", source.y)))
            app.player.send_pointer_event(app.POINTER_MOVE, 0, source.x, source.y, 0.0, 0.0, 0)
            app.player.send_pointer_event(app.POINTER_DOWN, 0, source.x, source.y, 0.0, 0.0, 0)
            if not await advance(2):
                return 1
            app.player.send_pointer_event(app.POINTER_MOVE, 0, target.x, target.y, 0.0, 0.0, 0)
            if not await advance(2):
                return 1
            app.player.send_pointer_event(app.POINTER_UP, 0, target.x, target.y, 0.0, 0.0, 0)
        elif kind == "key_until":
            var wanted: Array = action.get("until", [])
            var allowed: Array = action.get("only_when", [])
            var deadline := Time.get_ticks_msec() + int(action.get("timeout_ms", 30000))
            var attempts := 0
            var key_code := int(action.get("key_code", 13))
            if wanted.is_empty():
                record({"event": "failed", "label": label, "reason": "key_until requires an observation"})
                return 1
            while Time.get_ticks_msec() < deadline:
                var observation := state()
                if conditions_match(observation, wanted, snapshots):
                    break
                if conditions_match(observation, allowed, snapshots):
                    if app.player.send_key_event(true, key_code, 0, 0) != app.ENGINE_RESULT_OK or \
                            app.player.send_key_event(false, key_code, 0, 0) != app.ENGINE_RESULT_OK:
                        record({"event": "failed", "label": label, "reason": "key event rejected"})
                        return 1
                    attempts += 1
                if not await advance(clampi(int(action.get("interval_frames", 6)), 1, 120)):
                    return 1
            if not conditions_match(state(), wanted, snapshots):
                record({"event": "failed", "label": label, "reason": "key_until timed out",
                    "attempts": attempts, "state": last_state})
                return 2
            record({"event": "input", "label": label, "kind": kind, "attempts": attempts})
        elif kind == "desktop_escape":
            var escape := InputEventKey.new()
            escape.keycode = KEY_ESCAPE
            escape.pressed = true
            app._input(escape)
            if not await advance(1):
                return 1
            escape.pressed = false
            app._input(escape)
        elif kind == "key":
            var key := int(action.get("key_code", 13))
            app.player.send_key_event(true, key, 0, 0)
            if not await advance(int(action.get("hold_frames", 2))):
                return 1
            app.player.send_key_event(false, key, 0, 0)
        elif kind == "assert":
            if not conditions_match(state(), action.get("conditions", []), snapshots):
                record({"event": "failed", "label": label, "reason": "assertion", "state": last_state})
                return 1
        else:
            record({"event": "failed", "label": label, "reason": "unknown action"})
            return 1
        if not await advance(int(action.get("after_frames", 2))):
            var failure_error: String = app.player.get_last_error()
            record({"event": "failed", "label": label, "reason": "runtime error", "error": failure_error, "state": state()})
            return 1
        var current := state()
        if not String(current.get("runtime_error", "")).is_empty():
            record({"event": "failed", "label": label, "reason": "runtime error", "error": current.runtime_error, "state": current})
            return 1
        record({"event": "step_pass", "label": label})
    record({"event": "passed", "name": config.get("name", "regression")})
    return 0
