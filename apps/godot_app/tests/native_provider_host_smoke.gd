extends SceneTree

# Build the desktop extension with a single provider and pass its runtime ID
# after "--". This catches accidental dependencies on a second provider.
const Backend = preload("res://scripts/playback_backend.gd")
const Diagnostics = preload("res://scripts/diagnostic_session.gd")

func _initialize() -> void:
    call_deferred("_run")

func _run() -> void:
    var args := OS.get_cmdline_user_args()
    if args.size() != 1 or not ClassDB.class_exists("AetherRuntimePlayer"):
        printerr("Expected a built runtime extension and one provider ID")
        quit(2)
        return
    var runtime := args[0]
    var player: Object = ClassDB.instantiate("AetherRuntimePlayer")
    root.add_child(player as Node)
    var diagnostics := Diagnostics.new()
    root.add_child(diagnostics)
    OS.set_environment("AETHERKIRI_DIAGNOSTICS", "1")
    OS.set_environment("AETHERKIRI_DIAGNOSTIC_PROFILE", "baseline")
    var directory := DirAccess.create_temp("aether-provider-host")
    if directory == null or not player.has_native_host(runtime):
        printerr("Native host unavailable for ", runtime)
        quit(1)
        return
    var root_dir := directory.get_current_dir()
    for selection in [Backend.NATIVE, Backend.GODOT, Backend.NATIVE]:
        var native: bool = player.uses_native_session(runtime, selection, false)
        var expected := "native" if selection == Backend.NATIVE else "legacy"
        if not player.initialize_engine(root_dir, root_dir.path_join("cache"), native) \
                or player.get_engine_host() != expected \
                or player.set_engine_option("runtime", runtime) != 0 \
                or not diagnostics.start(player, Backend.renderer(selection)):
            printerr("Could not start ", runtime, " on ", expected, " host")
            player.destroy_engine()
            quit(1)
            return
        diagnostics.finish()
        player.destroy_engine()
        if not player.get_engine_host().is_empty():
            printerr("Unexpected active host after shutdown")
            quit(1)
            return
    print("NATIVE_PROVIDER_HOST_OK ", runtime)
    quit(0)
