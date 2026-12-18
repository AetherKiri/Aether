extends SceneTree

class TestShell extends "res://scripts/main.gd":
    func _ready() -> void:
        set_process(false)

class TestPlayer extends Node:
    var responses: Array = []
    var keys: Array = []

    func submit_platform_response(operation: String, argument: String) -> void:
        responses.append([operation, argument])

    func send_key_event(pressed: bool, key: int, _modifiers: int, _unicode: int) -> void:
        keys.append([key, pressed])

class MemoryPad extends "res://scripts/siglus_joypad_input.gd":
    var saved := false

    func save_config() -> Error:
        saved = true
        return OK

func _initialize() -> void:
    _run.call_deferred()

func _run() -> void:
    var app := TestShell.new()
    var runtime := TestPlayer.new()
    var pad := MemoryPad.new()
    app.player = runtime
    app.siglus_joypad = pad
    app.active_runtime_kind = app.RUNTIME_SIGLUS
    app.cached_startup_state = app.STARTUP_SUCCEEDED
    app.game_running = true
    app.viewport = TextureRect.new()
    app.add_child(app.viewport)
    app.add_child(runtime)
    root.add_child(app)
    var press := InputEventJoypadButton.new()
    press.button_index = JOY_BUTTON_A
    press.pressed = true
    app._input(press)
    assert(runtime.keys == [[13, true], [0x200, true]])

    const OP := "siglus_joypad_config"
    app._on_runtime_platform_request(OP, "id=27&text=")
    assert(not app._can_forward_game_input())
    assert(runtime.keys.slice(2) == [[13, false], [0x200, false]])
    var dialog := app.siglus_dialog as ConfirmationDialog
    assert(dialog.visible)
    var options := dialog.find_children("*", "OptionButton", true, false)
    assert(options.size() == 32)
    options[0].item_selected.emit(options[0].get_item_index(32))
    dialog.canceled.emit()
    assert(app._can_forward_game_input())
    assert(runtime.responses == [[OP, "id=27"]])
    assert(not pad.saved and pad.bindings[JOY_BUTTON_A] == 13)
    await process_frame

    app._on_runtime_platform_request(OP, "id=28")
    dialog = app.siglus_dialog
    options = dialog.find_children("*", "OptionButton", true, false)
    options[0].item_selected.emit(options[0].get_item_index(32))
    dialog.confirmed.emit()
    assert(pad.saved and pad.bindings[JOY_BUTTON_A] == 32)
    assert(runtime.responses == [[OP, "id=27"], [OP, "id=28"]])
    await process_frame
    app._input(press)
    app._siglus_joy_connection_changed(press.device, false)
    assert(runtime.keys.slice(4) == [[32, true], [0x200, true], [32, false], [0x200, false]])

    app._on_runtime_platform_request(OP, "id=29")
    dialog = app.siglus_dialog
    dialog.close_requested.emit()
    dialog.canceled.emit()
    assert(runtime.responses.size() == 3 and runtime.responses.back() == [OP, "id=29"])
    await process_frame
    app._on_runtime_platform_request(OP, "id=30")
    app._cleanup_runtime_platform_ui()
    assert(app.siglus_dialog == null and runtime.responses.size() == 3)
    await process_frame
    app._on_runtime_platform_request("siglus_font_config", "id=31&font=Round&fonts=Round%0AA%26B&bold=0&decoration=2")
    dialog = app.siglus_dialog
    options = dialog.find_children("*", "OptionButton", true, false)
    assert(options[0].item_count == 2 and options[1].selected == 2)
    options[0].select(1)
    dialog.confirmed.emit()
    var result := app._parse_platform_form(runtime.responses.back()[1])
    assert(result == {"id": "31", "font": "A&B", "bold": "0", "decoration": "2"})
    await process_frame
    app._on_runtime_platform_request("siglus_movie_config", "id=32&volume=133&enabled=1")
    dialog = app.siglus_dialog
    var volume := dialog.find_children("*", "HSlider", true, false)[0] as HSlider
    assert(volume.value == 133 and volume.editable)
    volume.value = 66
    dialog.confirmed.emit()
    result = app._parse_platform_form(runtime.responses.back()[1])
    assert(result == {"id": "32", "enabled": "1", "volume": "66"})
    assert(app._can_forward_game_input())
    app.game_running = false
    app.ui_motion.free()
    app.free()
    print("siglus_dialog_test: PASS")
    quit()
