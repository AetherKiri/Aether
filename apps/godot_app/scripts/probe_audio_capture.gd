extends RefCounted

# Optional probe instrumentation. Sample the real mixer, both Master and
# individual runtime channels. Keep only interval statistics.
var captures: Dictionary = {}
var totals: Dictionary = {}

# The mixer retires stopped playbacks asynchronously. An immediate quit after
# destroy_engine can strand the last Ogg playback on the audio thread.
static func destroy_and_drain(player) -> void:
    var tree: SceneTree = player.get_tree()
    var had_audio := false
    for child in player.get_children():
        if child is AudioStreamPlayer:
            had_audio = true
            break
    player.destroy_engine()
    if had_audio:
        # A stopped player no longer exposes get_stream_playback(), even
        # when the server still holds it. Keep pumping frames for several
        # mix buffers after the queued nodes have left the scene tree.
        await tree.process_frame
        await tree.create_timer(0.2, true, false, true).timeout

func _attach(bus_name: String, runtime_slot := false) -> void:
    var bus := AudioServer.get_bus_index(bus_name)
    if bus < 0:
        return
    if captures.has(bus_name):
        # A second launch can create a new bus under the previous slot name.
        for index in AudioServer.get_bus_effect_count(bus):
            if AudioServer.get_bus_effect(bus, index) == captures[bus_name]:
                return
    var capture := AudioEffectCapture.new()
    capture.buffer_length = 1.0
    # The native mixer replaces the trailing reverb when a channel is reused.
    # Leave it last and measure the dry signal at this tap. Master includes FX.
    var last := AudioServer.get_bus_effect_count(bus) - 1
    if runtime_slot and last >= 0 and AudioServer.get_bus_effect(bus, last) is AudioEffectReverb:
        AudioServer.add_bus_effect(bus, capture, last)
    else:
        AudioServer.add_bus_effect(bus, capture)
    captures[bus_name] = capture
    totals[bus_name] = _empty_interval()

static func _empty_interval() -> Dictionary:
    return {"frames": 0, "peak": 0.0, "squares": 0.0, "above_unity_frames": 0}

func start() -> void:
    _attach("Master")

func poll(player: Node) -> void:
    for child in player.get_children():
        if child is AudioStreamPlayer:
            if child.has_meta("runtime_audio_slot"):
                _attach(String(child.bus), true)
            elif child.has_meta("yuris_channel"):
                _attach(String(child.bus))
    for bus_name in captures.keys():
        if AudioServer.get_bus_index(bus_name) < 0:
            captures.erase(bus_name)
            totals.erase(bus_name)
            continue
        var capture: AudioEffectCapture = captures[bus_name]
        var buffer := capture.get_buffer(capture.get_frames_available())
        var total: Dictionary = totals[bus_name]
        for sample in buffer:
            var amplitude := maxf(absf(sample.x), absf(sample.y))
            total.peak = maxf(total.peak, amplitude)
            if amplitude > 1.0:
                total.above_unity_frames += 1
            total.squares += sample.x * sample.x + sample.y * sample.y
        total.frames += buffer.size()

func snapshot(player: Node) -> Dictionary:
    poll(player)
    var result := {"driver": AudioServer.get_driver_name(), "buses": {}, "players": []}
    for bus_name in totals:
        var total: Dictionary = totals[bus_name]
        var index := AudioServer.get_bus_index(bus_name)
        result.buses[bus_name] = {"frames": total.frames, "peak": total.peak,
            "rms": sqrt(total.squares / maxf(1.0, total.frames * 2.0)),
            # Bus effects see float samples before the bus volume is applied.
            "above_unity_frames": total.above_unity_frames,
            "volume_db": AudioServer.get_bus_volume_db(index),
            "discarded_total": captures[bus_name].get_discarded_frames(),
            "muted": AudioServer.is_bus_mute(index) if index >= 0 else false}
        totals[bus_name] = _empty_interval()
    for child in player.get_children():
        if child is AudioStreamPlayer and (child.has_meta("runtime_audio_slot") or child.has_meta("yuris_channel")):
            var key := "runtime_audio_slot" if child.has_meta("runtime_audio_slot") else "yuris_channel"
            result.players.append({"channel": child.get_meta(key), "bus": child.bus,
                "playing": child.playing, "paused": child.stream_paused,
                "volume": child.volume_linear, "pitch": child.pitch_scale,
                "position": child.get_playback_position() if child.playing else 0.0,
                "length": child.stream.get_length() if child.stream != null else 0.0,
                "loop": child.stream.loop if child.stream is AudioStreamOggVorbis else false})
    return result

func close() -> void:
    for bus_name in captures:
        var bus := AudioServer.get_bus_index(bus_name)
        if bus < 0:
            continue
        for effect in range(AudioServer.get_bus_effect_count(bus) - 1, -1, -1):
            if AudioServer.get_bus_effect(bus, effect) == captures[bus_name]:
                AudioServer.remove_bus_effect(bus, effect)
    captures.clear()
    totals.clear()
