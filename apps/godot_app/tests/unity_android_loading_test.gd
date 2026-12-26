extends SceneTree

class App extends "res://scripts/main.gd":
    var errors := []

    func _ready() -> void:
        ui_motion.reduced_motion = false
        add_child(ui_motion)
        shell_root = Control.new()
        add_child(shell_root)
        _build_loading_panel()

    func _process(_delta: float) -> void:
        pass

    func _show_message(message: String) -> void:
        errors.append(message)

class PlayerStub extends RefCounted:
    var state := "preparing"

    func get_state() -> String:
        return state

    func get_error() -> String:
        return "Import failed"

    func close() -> void:
        pass

var passed := false

func _initialize() -> void:
    call_deferred("_run")

func _run() -> void:
    await _check()
    quit(0 if passed else 1)

func _check() -> void:
    var app := App.new()
    root.add_child(app)
    for result in ["running", "closed", "error"]:
        app.shell_root.show()
        app._set_translation_loading_notice(true)
        var view = app.UnityPlayerView.new()
        app.add_child(view)
        view.timer = Timer.new()
        view.add_child(view.timer)
        view.host = app
        view.native = PlayerStub.new()
        view._show_android_loading()
        view._poll()
        assert(app.loading_panel.visible and not app.shell_root.visible)
        assert(app.loading_title_label.text == app._t("loading.title"))
        assert(not app.loading_detail_label.visible and view.status == null)
        await process_frame
        await process_frame
        var before := app.loading_ring.rotation
        await process_frame
        assert(app.loading_ring.rotation != before)
        view.native.state = result
        view._poll()
        await create_timer(0.35).timeout
        assert(not app.loading_panel.visible)
        if result == "running":
            assert(view.playing)
            view.close()
        await process_frame
    assert(app.errors == ["Import failed"])
    app.free()
    print("Unity Android loading tests passed")
    passed = true
