extends RefCounted

# On macOS Metal, adaptive/mailbox also enable CAMetalLayer display sync.
# Pace supported runtimes independently of the next drawable deadline.
var saved: Dictionary = {}
var last_draw_count := -1
var last_tick_drew := true
var idle := false
var active := false
var menu_open := false
var tick_phase := 0.0
var pending_seconds := 0.0
var present_phase := 0.0
var pending_frame := false

# Zero leaves presentation to display sync. Older profiles wrote an unused
# target (usually 80) even with the limiter off. Do not opt those users in.
const GAME_RATES := [0, 30, 60, 80, 90, 120, 144, 165, 240]
const UI_RATES := [0, 60]

static func read_game_fps(cfg: ConfigFile) -> int:
    var fallback := 60
    if cfg.get_value("rendering", "fps_limit_enabled", false):
        var legacy = cfg.get_value("rendering", "target_fps", 60)
        if legacy is int and legacy > 0:
            fallback = legacy
    var value = cfg.get_value("rendering", "game_fps", fallback)
    return value if value is int and value in GAME_RATES else 60

static func game_options(refresh_hz: float, selected: int) -> Array:
    var options := []
    for rate in GAME_RATES:
        if rate <= 60 or rate == selected or refresh_hz <= 0 or rate <= roundi(refresh_hz):
            options.append(rate)
    return options

func reset_tick() -> void:
    tick_phase = 0.0
    pending_seconds = 0.0
    present_phase = 0.0
    pending_frame = false

# These providers either poll another thread or use elapsed time. For unknown providers
# assume that a tick can advance a script by one authored frame.
static func independent_clock(runtime: String) -> bool:
    return runtime in ["onscripter", "system3", "xsystem35", "xsystem4",
        "advhd", "shiinario"]

func host_limit(ui_fps: int, game_fps: int, fixed_clock: bool) -> int:
    if not active:
        return ui_fps
    var cap := game_fps
    # At 30 FPS keep frame-counted games running at 60 and sample the latest
    # texture at 30. Native views with their own clocks do not need this.
    if fixed_clock and cap == 30:
        cap = 60
    if menu_open:
        return 0 if ui_fps == 0 or cap == 0 else maxi(ui_fps, cap)
    return cap

func should_present(rendered: bool, delta: float, half_rate: bool) -> bool:
    pending_frame = pending_frame or rendered
    if half_rate:
        present_phase += delta * 30.0
        var steps := floorf(present_phase + 0.0000001)
        if steps < 1.0:
            return false
        present_phase -= steps
    else:
        present_phase = 0.0
    var present := pending_frame
    pending_frame = false
    return present

# Keep fractional phase on 90/144 Hz displays, but never replay a backlog
# after a slow frame. Forward elapsed time exactly once, including skipped draws.
func tick_delta(delta: float, runtime: String, game_fps: int, host_fps: int) -> float:
    var limit := game_fps if independent_clock(runtime) else 60
    # The bridge already has an accumulator for Artemis.
    if runtime == "artemis":
        limit = 0
    if limit == 0 or (host_fps > 0 and host_fps <= limit):
        var elapsed := pending_seconds + delta
        tick_phase = 0.0
        pending_seconds = 0.0
        return elapsed
    pending_seconds += delta
    tick_phase += delta * limit
    var steps := floorf(tick_phase + 0.0000001)
    if steps < 1.0:
        return 0.0
    tick_phase -= steps
    var elapsed := pending_seconds
    pending_seconds = 0.0
    return elapsed

# Low-processor mode skips buffer swaps on a static screen. Without VSync
# those ticks can run faster than the display. Keep polling input at 60 Hz
# while idle and resume the configured cadence on consecutive presentations.
func polling_delay_usec(draw_count: int, active_usec: int) -> int:
    var drew := draw_count != last_draw_count
    if drew == last_tick_drew:
        idle = not drew
    last_draw_count = draw_count
    last_tick_drew = drew
    return maxi(active_usec, 16667) if idle else active_usec

func enter(runtime: String, platform: String, driver: String, vsync: int,
        max_fps: int, refresh_hz: float, runtime_limit: int = 60) -> Dictionary:
    if not saved.is_empty() or runtime not in ["yuris", "bgi", "systemc", "exhibit", "advhd", "kaguya", "silky", "nekosdk", "csystem", "malie", "eagls", "ats", "tmrhiro", "majiro", "unity"] or platform != "macOS" or driver != "metal":
        return {}
    if vsync == DisplayServer.VSYNC_DISABLED:
        return {}
    saved = {"vsync": vsync, "max_fps": max_fps}
    return {"vsync": DisplayServer.VSYNC_DISABLED, "max_fps": frame_limit(refresh_hz, runtime_limit)}

# Metal display sync is disabled during these sessions. Supply an explicit
# display cadence even in automatic mode so an idle swap chain cannot spin.
func frame_limit(refresh_hz: float, runtime_limit: int) -> int:
    var host_limit := int(saved.get("max_fps", 0))
    var cap := runtime_limit if runtime_limit > 0 else 60
    if refresh_hz > 0.0:
        var display_fps := maxi(1, roundi(refresh_hz))
        cap = mini(cap, display_fps) if runtime_limit > 0 else display_fps
    return mini(cap, host_limit) if host_limit > 0 else cap

func leave() -> Dictionary:
    var previous := saved
    saved = {}
    return previous
