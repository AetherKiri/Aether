extends SceneTree

const MAIN_SCRIPT := preload("res://scripts/main.gd")

func _initialize() -> void:
    var app = MAIN_SCRIPT.new()
    var expected := str(ProjectSettings.get_setting(
        "application/config/version",
        "development"
    ))
    assert(app._application_version_text() == expected)
    var details: Dictionary = app._about_build_details()
    assert(details.build_type == ("Debug" if OS.is_debug_build() else "Release"))
    if FileAccess.file_exists("res://data/build_commit.txt"):
        var revision := FileAccess.get_file_as_string("res://data/build_commit.txt").strip_edges()
        if not revision.is_empty():
            assert(details.commit == revision.left(10))
    assert(app._application_version_text() == expected)
    var fingerprint := "ab".repeat(32)
    assert(app._signature_label(fingerprint.to_upper(), fingerprint) == "settings.official_signature")
    assert(app._signature_label("cd".repeat(32), fingerprint) == "settings.other_signature")
    assert(app._signature_label("", "") == "settings.unknown")
    assert(app._signature_label("z".repeat(64), fingerprint) == "settings.unknown")
    app.ui_motion.free()
    app.free()
    print("app_version_test: PASS")
    quit(0)
