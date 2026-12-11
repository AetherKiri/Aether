extends Node

signal busy_changed(active: bool)
signal finished(status: String)

const RECORD_TYPES := {
    "aetherkiri_videos.json": TYPE_ARRAY,
    "aetherkiri_hidden_videos.json": TYPE_DICTIONARY,
    "aetherkiri_video_progress.json": TYPE_DICTIONARY,
    "aether_flash.json": TYPE_ARRAY,
    "aether_flash_hidden.json": TYPE_DICTIONARY,
}

var busy := false
var worker: Thread

static func payload(root: String = "user://") -> String:
    var directory := DirAccess.open(root)
    if directory == null:
        return ""
    var records := {}
    for name: String in RECORD_TYPES:
        if directory.is_link(name) or not directory.file_exists(name):
            continue
        var file := FileAccess.open(root.path_join(name), FileAccess.READ)
        if file == null:
            continue
        var json := JSON.new()
        if json.parse(file.get_as_text()) == OK and typeof(json.data) == RECORD_TYPES[name]:
            records[name] = json.data
    if records.is_empty():
        return ""
    return escape_jni_json(JSON.stringify({"format": "aether.godot-media", "version": 1, "records": records}, "", false, true))

static func escape_jni_json(text: String) -> String:
    # JavaClassWrapper passes strings through JNI NewStringUTF. Escape supplementary
    # characters as JSON surrogate pairs so their paths survive that conversion.
    var chunks := PackedStringArray()
    var start := 0
    for index in text.length():
        var code := text.unicode_at(index)
        if code > 0xffff:
            chunks.append(text.substr(start, index - start))
            code -= 0x10000
            chunks.append("\\u%04x\\u%04x" % [0xd800 + (code >> 10), 0xdc00 + (code & 0x3ff)])
            start = index + 1
    if chunks.is_empty():
        return text
    chunks.append(text.substr(start))
    return "".join(chunks)

func start() -> void:
    if busy:
        return
    worker = Thread.new()
    _set_busy(true)
    if worker.start(payload) != OK:
        worker = null
        _set_busy(false)
        finished.emit("error")
        return
    while worker.is_alive():
        await get_tree().process_frame
    var data := String(worker.wait_to_finish())
    worker = null
    var status := "empty" if data.is_empty() else await _save_json(data, "Aether-media-records.json")
    _set_busy(false)
    finished.emit(status)

func save_json(data: String, filename: String) -> String:
    if busy:
        return "busy"
    _set_busy(true)
    var status := await _save_json(data, filename)
    _set_busy(false)
    return status

func _save_json(data: String, filename: String) -> String:
    var runtime := Engine.get_singleton("AndroidRuntime")
    var activity = runtime.getActivity() if runtime != null else null
    var bridge = JavaClassWrapper.wrap("org.aether.mobile.MediaRecordsBackup") if activity != null else null
    if bridge == null or not bridge.save(activity, data, filename):
        return "error"
    while true:
        await get_tree().create_timer(0.25).timeout
        var response := String(bridge.takeResultJSON())
        if response.is_empty():
            continue
        var result = JSON.parse_string(response)
        return str(result.get("status", "error")) if result is Dictionary else "error"
    return "error"

func _set_busy(active: bool) -> void:
    busy = active
    busy_changed.emit(active)

func _exit_tree() -> void:
    if worker != null and worker.is_started():
        worker.wait_to_finish()
