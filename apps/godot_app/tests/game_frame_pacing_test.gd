extends SceneTree

const Pacing = preload("res://scripts/game_frame_pacing.gd")

func _check_settings() -> void:
    var cfg := ConfigFile.new()
    assert(Pacing.read_game_fps(cfg) == 60)
    cfg.set_value("rendering", "target_fps", 80)
    cfg.set_value("rendering", "fps_limit_enabled", false)
    assert(Pacing.read_game_fps(cfg) == 60)
    cfg.set_value("rendering", "fps_limit_enabled", true)
    assert(Pacing.read_game_fps(cfg) == 80)
    cfg.set_value("rendering", "game_fps", 0)
    assert(Pacing.read_game_fps(cfg) == 0)
    cfg.set_value("rendering", "game_fps", -1)
    assert(Pacing.read_game_fps(cfg) == 60)
    cfg.set_value("rendering", "game_fps", "invalid")
    assert(Pacing.read_game_fps(cfg) == 60)
    assert(Pacing.game_options(60.0, 60) == [0, 30, 60])
    assert(120 in Pacing.game_options(119.88, 60))
    assert(144 not in Pacing.game_options(120.0, 60))
    assert(144 in Pacing.game_options(60.0, 144))
    assert(120 in Pacing.game_options(-1.0, 60))

func _check_tick_timing() -> void:
    var policy := Pacing.new()
    policy.active = true
    assert(policy.host_limit(0, 30, true) == 60)
    assert(policy.host_limit(0, 30, false) == 30)
    # A one-off dirty frame must survive until the next presentation.
    assert(not policy.should_present(true, 1.0 / 60, true))
    assert(policy.should_present(false, 1.0 / 60, true))
    var presentations := 0
    for frame in range(60):
        if policy.should_present(true, 1.0 / 60, true):
            presentations += 1
    assert(presentations == 30)
    assert(not policy.should_present(true, 1.0 / 60, true))
    policy.reset_tick()
    assert(not policy.should_present(false, 1.0 / 60, false))
    assert(policy.tick_delta(1.0 / 120, "artemis", 120, 120) == 1.0 / 120)
    for hz in [60, 80, 90, 120, 144, 165, 240]:
        for runtime in ["wa2", "unknown", "majiro", "kirikiri", "advhd", "onscripter"]:
            var ticks := 0
            var elapsed := 0.0
            for frame in range(hz * 3):
                var step := policy.tick_delta(1.0 / hz, runtime, 0, 0)
                if step > 0.0:
                    ticks += 1
                    elapsed += step
            assert(ticks == (hz if runtime in ["advhd", "onscripter"] else 60) * 3)
            assert(is_equal_approx(elapsed, 3.0))
            policy.reset_tick()
    # A 120 Hz menu must not accelerate even a time-based game set to 60.
    assert(policy.tick_delta(1.0 / 120, "advhd", 60, 0) == 0.0)
    assert(is_equal_approx(policy.tick_delta(1.0 / 120, "advhd", 60, 0), 1.0 / 60))
    assert(policy.tick_delta(1.0 / 120, "wa2", 120, 120) == 0.0)
    policy.reset_tick()
    assert(is_equal_approx(policy.tick_delta(0.5, "wa2", 120, 120), 0.5))
    assert(policy.tick_delta(1.0 / 120, "wa2", 120, 120) == 0.0)
    assert(is_equal_approx(policy.tick_delta(1.0 / 60, "wa2", 60, 60), 0.025))

func _init() -> void:
    _check_settings()
    _check_tick_timing()
    var policy := Pacing.new()
    for context in [["kirikiri", "macOS", "metal"], ["yuris", "Windows", "vulkan"],
            ["yuris", "macOS", "opengl3"], ["yuris", "iOS", "metal"],
            ["bgi", "Windows", "vulkan"], ["bgi", "macOS", "opengl3"],
            ["bgi", "iOS", "metal"], ["kaguya", "iOS", "metal"],
            ["kaguya", "macOS", "opengl3"], ["unity", "macOS", "opengl3"],
            ["unity", "iOS", "metal"], ["unity", "Linux", "vulkan"]]:
        assert(policy.enter(context[0], context[1], context[2], 1, 0, 60.0).is_empty())
        assert(policy.leave().is_empty())
    assert(policy.enter("yuris", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    # A repeated launch callback must not overwrite the saved shell state.
    assert(policy.enter("yuris", "macOS", "metal", 0, 60, 60.0).is_empty())
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.leave().is_empty())
    assert(policy.enter("yuris", "macOS", "metal", 2, 30, 60.0) == {"vsync": 0, "max_fps": 30})
    assert(policy.leave() == {"vsync": 2, "max_fps": 30})
    assert(policy.enter("yuris", "macOS", "metal", 1, 0, -1.0).max_fps == 60)
    policy.leave()
    assert(policy.enter("yuris", "macOS", "metal", 1, 0, 50.0).max_fps == 50)
    policy.leave()
    assert(policy.enter("yuris", "macOS", "metal", 0, 0, 60.0).is_empty())
    # BGI's software compositor does not need to run at ProMotion's 120 Hz.
    assert(policy.enter("bgi", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.enter("bgi", "macOS", "metal", 0, 60, 120.0).is_empty())
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("bgi", "macOS", "metal", 2, 45, 120.0) == {"vsync": 0, "max_fps": 45})
    assert(policy.leave() == {"vsync": 2, "max_fps": 45})
    assert(policy.enter("exhibit", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("systemc", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("systemc", "iOS", "metal", 1, 0, 120.0).is_empty())
    assert(policy.enter("silky", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("nekosdk", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("csystem", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("malie", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("eagls", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("ats", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("tmrhiro", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("silky", "Android", "vulkan", 1, 0, 90.0).is_empty())
    assert(policy.enter("kaguya", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("kaguya", "macOS", "metal", 1, 45, 120.0).max_fps == 45)
    assert(policy.leave() == {"vsync": 1, "max_fps": 45})
    assert(policy.enter("advhd", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.frame_limit(120.0, 90) == 90)
    assert(policy.frame_limit(120.0, 144) == 120)
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("advhd", "macOS", "metal", 1, 75, 120.0, 90).max_fps == 75)
    assert(policy.leave() == {"vsync": 1, "max_fps": 75})
    assert(policy.enter("advhd", "iOS", "metal", 1, 0, 120.0).is_empty())
    # Embedded Unity already paces its own Metal queue. Avoid synchronizing
    # the host's receive tick to a second drawable, then restore the library.
    assert(policy.enter("unity", "macOS", "metal", 1, 0, 120.0) == {"vsync": 0, "max_fps": 60})
    assert(policy.leave() == {"vsync": 1, "max_fps": 0})
    assert(policy.enter("unity", "macOS", "metal", 1, 45, 60.0).max_fps == 45)
    assert(policy.leave() == {"vsync": 1, "max_fps": 45})
    assert(policy.enter("unity", "macOS", "metal", 1, 0, 120.0, 0).max_fps == 120)
    assert(policy.frame_limit(120.0, 90) == 90)
    assert(policy.frame_limit(-1.0, 0) == 60)
    policy.leave()
    var active_usec := 6900
    for frame in [20, 21, 22, 22]:
        assert(policy.polling_delay_usec(frame, active_usec) == active_usec)
    for frame in [22, 22, 23, 23, 24]:
        assert(policy.polling_delay_usec(frame, active_usec) == 16667)
    assert(policy.polling_delay_usec(25, active_usec) == active_usec)
    assert(policy.polling_delay_usec(25, 20000) == 20000)
    assert(policy.polling_delay_usec(25, 20000) == 20000)
    print("Game frame pacing lifecycle regression passed")
    quit(0)
