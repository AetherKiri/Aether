extends RefCounted

var runtime := OS.get_executable_path().get_base_dir().path_join("aether-unity")
var process := -1
var state_file := ""
var failure := ""


func get_versions() -> PackedStringArray:
    var versions := PackedStringArray()
    if not FileAccess.file_exists(runtime.path_join("aether-unity-host")):
        return versions
    for version in DirAccess.get_directories_at(runtime):
        if can_load_mono(version):
            versions.append(version)
    return versions


func can_load_mono(version: String) -> bool:
    var pack := runtime.path_join(version)
    return FileAccess.file_exists(pack.path_join("pack-id")) and FileAccess.file_exists(pack.path_join("LinuxPlayer"))


func open(source: String, version: String, cache: String, saves: String) -> void:
    close()
    failure = ""
    cache = ProjectSettings.globalize_path(cache)
    var error := DirAccess.make_dir_recursive_absolute(cache)
    if error != OK:
        failure = error_string(error)
        return
    state_file = cache.path_join("session-%s-%s" % [OS.get_process_id(), Time.get_ticks_usec()])
    process = OS.create_process(runtime.path_join("aether-unity-host"), [source, version, cache, ProjectSettings.globalize_path(saves), state_file])
    if process <= 0:
        failure = "Could not start the bundled Unity player."


func get_state() -> String:
    if not failure.is_empty():
        return "error"
    if process <= 0:
        return "closed"
    var state := ""
    if FileAccess.file_exists(state_file):
        state = FileAccess.get_file_as_string(state_file)
    if state.begins_with("error\n"):
        failure = state.trim_prefix("error\n")
        return "error"
    if not OS.is_process_running(process):
        var code := OS.get_process_exit_code(process)
        process = -1
        if code != 0 or state != "running":
            failure = "Unity exited during playback (%d). %s" % [code, state_file.get_base_dir().path_join("Player.log")]
            return "error"
        return "closed"
    return "running" if state == "running" else "preparing"


func get_error() -> String:
    return failure


func close() -> void:
    if process > 0 and OS.is_process_running(process):
        OS.kill(process)
    process = -1
    if not state_file.is_empty():
        DirAccess.remove_absolute(state_file)
    state_file = ""
