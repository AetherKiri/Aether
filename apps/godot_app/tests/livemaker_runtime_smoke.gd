extends SceneTree

const Locations = preload("res://scripts/game_save_locations.gd")
var player: Object
var fixture: DirAccess

func _initialize() -> void:
    call_deferred("_run")

func _fail(message: String) -> void:
    if player != null:
        printerr(message, " ", player.get_last_error())
        player.destroy_engine()
        player.free()
    else:
        printerr(message)
    quit(1)

func _run() -> void:
    fixture = DirAccess.create_temp("aether-livemaker")
    if fixture == null or not ClassDB.class_exists("AetherRuntimePlayer"):
        _fail("Missing workspace or extension")
        return
    var base := fixture.get_current_dir()
    var game := base.path_join("game")
    var writable := base.path_join("profile")
    var source := ProjectSettings.globalize_path("res://../../packages/AetherLiveMaker/tests/fixtures")
    DirAccess.make_dir_recursive_absolute(game)
    DirAccess.make_dir_recursive_absolute(writable)
    # The archive contains a compiled entry script. The loose LSC wins.
    for relative in ["game.exe", "render/pic.gal"]:
        if DirAccess.copy_absolute(source.path_join(relative), game.path_join(relative.get_file())) != OK:
            _fail("Cannot stage LiveMaker fixture")
            return
    var entry := FileAccess.open(game.path_join("ゲームメイン.lsc"), FileAccess.WRITE)
    if entry == null:
        _fail("Cannot stage LiveMaker entry")
        return
    entry.store_string("""<?xml version="1.0" encoding="utf-8"?>
<Page><Version>200</Version><Command>
<Item Command="ImgNew"><Name>"sprite"</Name><Source>"pic.gal"</Source><PR_LEFT>10</PR_LEFT><PR_TOP>10</PR_TOP></Item>
<Item Command="EditNew"><Name>"input"</Name><PR_LEFT>80</PR_LEFT><PR_TOP>50</PR_TOP><PR_WIDTH>200</PR_WIDTH><PR_HEIGHT>32</PR_HEIGHT></Item>
<Item Command="Wait"><Calc>TRUE</Calc><Time>60000</Time></Item>
</Command></Page>""")
    entry.close()
    player = ClassDB.instantiate("AetherRuntimePlayer")
    root.add_child(player as Node)
    for host in ["native", "legacy"]:
        var route: Dictionary = player.resolve_game_launch({"path": game.path_join("game.exe"), "host_preference": host})
        if route.get("engine_option") != "livemaker" or route.get("host") != host or route.get("entry") != game:
            _fail("Incorrect LiveMaker launch route " + str(route))
            return
        if not player.initialize_engine(writable, writable.path_join("cache"), host == "native") or player.get_engine_host() != host:
            _fail("Cannot initialize " + host)
            return
        if player.set_engine_option("runtime", route.engine_option) != OK or player.open_game(route.entry, true) != OK:
            _fail("Cannot open LiveMaker")
            return
        for i in range(1800):
            if player.get_startup_state() in [2, 3]:
                break
            await process_frame
        if player.get_startup_state() != 2:
            _fail("Startup failed")
            return
        for i in range(5):
            if player.tick(1.0 / 60.0) != OK:
                _fail("Tick failed")
                return
        var frame: Dictionary = player.read_frame_rgba()
        var rgba: PackedByteArray = frame.get("rgba", PackedByteArray())
        var offset := (10 * 800 + 10) * 4
        if frame.get("width") != 800 or frame.get("height") != 600 or rgba.slice(offset, offset + 4) != PackedByteArray([255, 0, 0, 255]):
            _fail("Missing red sprite in LiveMaker frame")
            return
        var edit: Dictionary = player.get_text_input_state()
        if not edit.get("ime_active") or not edit.get("attention_point_valid") or int(edit.attention_x) < 80:
            _fail("Missing LiveMaker caret")
            return
        if player.send_text_input("春🌙") != OK or player.tick(1.0 / 60.0) != OK:
            _fail("Cannot commit text")
            return
        edit = player.get_text_input_state()
        if edit.get("text") != "春🌙" or edit.get("selection_start") != 2 or edit.get("selection_end") != 2:
            _fail("LiveMaker selection must use Unicode scalar offsets")
            return
        var bank := String(Locations.resolve(game, "livemaker", {}, writable).main.path)
        if player.pause() != OK or not FileAccess.file_exists(bank.path_join("save.dat")):
            _fail("Suspending LiveMaker must flush the status before close")
            return
        if player.resume() != OK:
            _fail("LiveMaker could not resume")
            return
        player.destroy_engine()
        if not FileAccess.file_exists(bank.path_join("save.dat")) or FileAccess.file_exists(game.path_join("save.dat")):
            _fail("LiveMaker must use its own save bank")
            return
    player.free()
    print("LIVEMAKER_RUNTIME_SMOKE_OK")
    quit(0)
