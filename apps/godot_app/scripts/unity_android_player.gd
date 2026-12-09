extends RefCounted

var launcher = JavaClassWrapper.wrap("org.aether.unity.UnityLauncher")
var activity = Engine.get_singleton("AndroidRuntime").getActivity()
var state_file := ""
var error := ""


func get_versions() -> PackedStringArray:
    var versions := PackedStringArray()
    for version: String in ["2017.4.8f1", "2018.2.19f1"]:
        if can_load_mono(version):
            versions.append(version)
    return versions


func can_load_mono(version: String) -> bool:
    return launcher != null and launcher.supported(activity, version)


func open(source: String, version: String, cache: String, saves: String) -> void:
    error = ""
    state_file = launcher.open(activity, source, version, ProjectSettings.globalize_path(cache), ProjectSettings.globalize_path(saves))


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
    if not state_file.is_empty():
        launcher.close(activity, state_file)
        state_file = ""
