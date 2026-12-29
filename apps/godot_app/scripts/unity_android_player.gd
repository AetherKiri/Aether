extends RefCounted

var launcher = JavaClassWrapper.wrap("org.aether.unity.UnityLauncher")
var activity = Engine.get_singleton("AndroidRuntime").getActivity()
var state_file := ""
var error := ""
var overlay


func get_versions() -> PackedStringArray:
    var versions := PackedStringArray()
    if launcher == null:
        return versions
    var raw := String(launcher.versions(activity))
    if not raw.is_empty():
        for version in raw.split("\n", false):
            if can_load_mono(version):
                versions.append(version)
        return versions
    for version: String in ["2017.4.8f1", "2018.2.19f1", "2018.3.10f1", "2020.3.48f1", "2021.3.45f1", "2022.3.26f1", "6000.3.12f1"]:
        if can_load_mono(version):
            versions.append(version)
    return versions


func get_il2cpp_versions() -> PackedStringArray:
    if launcher == null:
        return PackedStringArray()
    return String(launcher.il2cppVersions(activity)).split("\n", false)


func can_load_mono(version: String) -> bool:
    return launcher != null and launcher.supported(activity, version)


func open(source: String, version: String, cache: String, saves: String) -> void:
    error = ""
    overlay = launcher.open(activity, source, version, ProjectSettings.globalize_path(cache), ProjectSettings.globalize_path(saves))
    state_file = overlay.statePath()


func get_overlay_metrics() -> Dictionary:
    var values = overlay.takeMetrics()
    if values != null and values.size() == 7:
        return {"width": values[0], "height": values[1], "safe_x": values[2], "safe_y": values[3],
            "safe_w": values[4], "safe_h": values[5], "scale": values[6]}
    return {}


func poll_overlay_events() -> Array:
    var points = overlay.pollTouches()
    var events := []
    if points != null:
        for i in range(0, points.size(), 4):
            events.append({"index": points[i], "phase": points[i + 1], "x": points[i + 2], "y": points[i + 3]})
    return events


func present_controls(image: Image, regions: Array) -> void:
    var rects := PackedFloat32Array()
    for region in regions:
        rects.append_array(PackedFloat32Array(region))
    if image.get_format() != Image.FORMAT_RGBA8:
        image.convert(Image.FORMAT_RGBA8)
    overlay.present(image.get_data(), image.get_width(), image.get_height(), rects)


func send_key_event(pressed: bool, code: int, _modifiers: int) -> void:
    overlay.key(code, pressed)


func send_pointer_event(kind: int, x: float, y: float, _dx: float, dy: float, button: int, pressed: bool) -> void:
    overlay.pointer(kind, x, y, dy, button, pressed)


func show_keyboard() -> void:
    overlay.showKeyboard()


func get_state() -> String:
    if state_file.is_empty():
        return "closed"
    if not FileAccess.file_exists(state_file):
        return "preparing"
    var state := FileAccess.get_file_as_string(state_file)
    if state.begins_with("error\n"):
        error = state.trim_prefix("error\n")
        return "error"
    return state


func get_error() -> String:
    return error


func close() -> void:
    if overlay != null:
        overlay.close()
    if not state_file.is_empty():
        launcher.close(activity, state_file)
        state_file = ""
