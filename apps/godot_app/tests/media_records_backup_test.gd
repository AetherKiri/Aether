extends SceneTree

const Backup := preload("res://scripts/media_records_backup.gd")

var failures := 0

func expect(condition: bool, message: String) -> void:
    if not condition:
        failures += 1
        push_error(message)

func write(root: String, name: String, data: String) -> void:
    var file := FileAccess.open(root.path_join(name), FileAccess.WRITE)
    file.store_string(data)

func _initialize() -> void:
    var fixture := DirAccess.create_temp("aether-media-export")
    var path := fixture.get_current_dir()
    write(path, "settings.json", "{\"private\":true}")
    expect(Backup.payload(path).is_empty(), "Unrelated files cannot create a media backup")
    var movie := "/storage/映画/第一話🎬.mp4"
    var flash := "/storage/Flash/触れる.swf"
    var records := {
        "aetherkiri_videos.json": [{"path": movie}],
        "aetherkiri_hidden_videos.json": {movie: 1700000021},
        "aetherkiri_video_progress.json": {movie: {"position": 7.375, "duration": 30, "updated": 1710111111.125}},
        "aether_flash.json": [{"path": flash}],
        "aether_flash_hidden.json": {},
    }
    var originals := {}
    for name: String in records:
        originals[name] = JSON.stringify(records[name])
        write(path, name, originals[name])
    var text := Backup.payload(path)
    expect(not text.contains("🎬"), "The JNI string must encode supplementary characters as JSON escapes")
    var result: Dictionary = JSON.parse_string(text)
    expect(result.keys().size() == 3 and result.format == "aether.godot-media" and result.version == 1,
        "The backup must use the versioned Godot media envelope")
    # Parse both sides with Godot's JSON numeric representation.
    expect(result.records == JSON.parse_string(JSON.stringify(records)), "All five records must round-trip unchanged")
    for name: String in originals:
        expect(FileAccess.get_file_as_string(path.path_join(name)) == originals[name], "Export changed " + name)
    write(path, "aether_flash.json", "[")
    write(path, "aetherkiri_videos.json", "{}")
    fixture.remove("aetherkiri_hidden_videos.json")
    if OS.get_name() in ["macOS", "Linux"]:
        expect(fixture.create_link(path.path_join("settings.json"), path.path_join("aetherkiri_hidden_videos.json")) == OK,
            "Set up a linked record")
    var partial: Dictionary = JSON.parse_string(Backup.payload(path))
    expect(partial.records.size() == 2 and partial.records.has("aetherkiri_video_progress.json")
        and partial.records.has("aether_flash_hidden.json"), "Skip malformed, wrong-shaped, missing or linked records individually")
    if failures == 0:
        print("MEDIA_RECORDS_BACKUP_OK")
    quit(1 if failures else 0)
