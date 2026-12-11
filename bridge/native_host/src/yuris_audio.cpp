#include "yuris_audio.h"
#include "clip_playback.h"
#include "yuris_audio_fade.h"

#include <algorithm>
#include <array>
#include <charconv>
#include <cctype>
#include <map>
#include <string>

namespace aether::native_host {
namespace {

struct Channel : aetherkiri::yuris::AudioFadeState {
    ClipPlayback clip;
    std::string id;
    std::string path;
    int loops = 1;
    int remaining = 1;
    int restart = 0;
    float pitch = 1;
    float pan = 0;
    std::array<int, 2> last_level{-1, -1};
    bool enabled = true;
    bool stopping = false;
};

std::string AudioKey(std::string_view id) {
    constexpr std::string_view spaces = " \t\r\n";
    const auto start = id.find_first_not_of(spaces);
    if (start == std::string_view::npos) return "S0/";
    std::string key(id.substr(start, id.find_last_not_of(spaces) - start + 1));
    for (auto &c : key) c = c == '\\' ? '/' : std::toupper(static_cast<unsigned char>(c));
    return key.compare(0, 2, ":/") == 0 ? key.substr(2) : "S0/" + key;
}

bool Within(std::string_view name, std::string_view key) {
    return name == key || (!key.empty() && key.back() == '/' && name.substr(0, key.size()) == key);
}

int Number(std::string_view text, int fallback = 0) {
    if (text.empty()) return fallback;
    int value;
    const auto end = text.data() + text.size();
    const auto parsed = std::from_chars(text.data(), end, value);
    return parsed.ec == std::errc{} && parsed.ptr == end ? value : fallback;
}

} // namespace

struct YurisAudio::State {
    explicit State(engine_handle_t value) : engine(value) {}

    ~State() {
        auto current = context.MakeCurrent();
        if (current) Reset();
    }

    void Reset() {
        for (auto &channel : channels) channel.second.clip.Release();
        channels.clear();
    }

    double GroupGain(const std::string &key) const {
        const auto gain = [&](std::string_view group) {
            const auto entry = channels.find(group);
            if (entry == channels.end()) return 1.0;
            return entry->second.enabled ? entry->second.current : 0.0;
        };
        double value = gain({});
        for (auto slash = key.find('/'); slash != std::string::npos; slash = key.find('/', slash + 1)) {
            value *= gain(std::string_view(key).substr(0, slash + 1));
        }
        return value;
    }

    void Apply(const std::string &key, Channel &channel) const {
        if (!channel.clip.source) return;
        const float gain = channel.enabled ? static_cast<float>(channel.current * GroupGain(key)) : 0;
        channel.clip.SetControls(gain, channel.pan, channel.pitch);
    }

    void Complete(const std::string &id) const {
        engine_submit_platform_response(engine, "yuris.audio.ended", id.c_str());
    }

    bool Handle(std::string_view operation, const std::array<std::string_view, 10> &fields, size_t used) {
        if (operation == "reset") {
            Reset();
            return true;
        }
        const auto key = AudioKey(fields[0]);
        if (operation == "stop") {
            for (auto it = channels.begin(); it != channels.end();) {
                if (!Within(it->first, key)) {
                    ++it;
                    continue;
                }
                it->second.clip.Release();
                it = channels.erase(it);
            }
            return true;
        }
        if (operation == "pause") {
            for (auto &[name, channel] : channels) {
                if (!channel.clip.source || !Within(name, key)) continue;
                channel.clip.paused = Number(fields[1]) != 0;
                channel.clip.SetPaused(paused || channel.clip.paused);
            }
            return true;
        }
        if (used < 7) return false;
        auto &channel = channels[key];
        const bool playing_operation = operation == "play" || operation == "restore" || operation == "resume";
        const bool group = key.empty() || key.back() == '/';
        if (!group && (playing_operation || operation == "load") && !fields[1].empty() &&
            (channel.path != fields[1] || !channel.clip.source)) {
            ClipPlayback next;
            const std::string path(fields[1]);
            if (!next.Load(path.c_str(), true)) return false;
            channel.path = path;
            channel.clip.Release();
            channel.clip = std::move(next);
            channel.id = fields[0];
            channel.last_level = {-1, -1};
        }

        const bool start = channel.clip.source && (operation == "play" || operation == "restore" ||
            (operation == "resume" && (!channel.clip.started || channel.clip.Finished())));
        channel.loops = std::max(0, Number(fields[2]));
        channel.enabled = used < 8 || Number(fields[7]) != 0;
        channel.pitch = 0.5f + std::clamp(Number(fields[5]), 0, 512) / 512.0f;
        channel.pan = std::clamp(Number(fields[4]) / 256.0f - 1.0f, -1.0f, 1.0f);
        channel.restart = std::max(0, Number(fields[9]));
        const bool halt = operation == "halt";
        const int fade = std::max(0, Number(fields[6]));
        if (start && fade > 0 && operation != "restore") channel.current = 0;
        // Retain an active fade-to-stop while the guest updates ducking controls.
        if (!(channel.stopping && channel.duration > 0 && operation == "update")) {
            channel.volume = halt ? 0 : std::clamp(Number(fields[3]) / 256.0, 0.0, 1.0);
            channel.from = channel.current;
            channel.duration = operation == "restore" ? 0 : fade;
            channel.elapsed = 0;
            channel.stopping = halt;
            if (channel.duration == 0) channel.current = channel.volume;
        }
        if (group) {
            for (auto &[name, child] : channels) {
                if (key.empty() || Within(name, key)) Apply(name, child);
            }
        } else if (channel.clip.source) {
            Apply(key, channel);
            channel.clip.SetLoopStart(channel.restart);
            channel.clip.SetLooping(channel.loops == 0);
            if (start) {
                channel.remaining = channel.loops;
                channel.clip.Play(std::max(0, Number(fields[8])));
                channel.clip.SetPaused(paused);
            } else if (operation == "resume") {
                channel.clip.paused = false;
                channel.clip.SetPaused(paused);
            }
            if (halt && fade == 0) channel.clip.Stop();
        }
        return alGetError() == AL_NO_ERROR;
    }

    engine_handle_t engine;
    ClipAudioContext context;
    std::map<std::string, Channel, std::less<>> channels;
    bool paused = false;
};

YurisAudio::YurisAudio(engine_handle_t engine) : state_(std::make_unique<State>(engine)) {}
YurisAudio::~YurisAudio() = default;

bool YurisAudio::Handle(const PlatformRequest &request) {
    constexpr std::string_view prefix = "yuris.audio.";
    if (request.operation.compare(0, prefix.size(), prefix) != 0) return false;
    const auto operation = std::string_view(request.operation).substr(prefix.size());
    std::array<std::string_view, 10> fields{};
    auto remaining = std::string_view(request.argument);
    size_t used = 0;
    for (auto &field : fields) {
        ++used;
        const auto next = remaining.find('\t');
        field = remaining.substr(0, next);
        if (next == std::string_view::npos) break;
        remaining.remove_prefix(next + 1);
    }
    const auto handle = [&] {
        if (!state_->context.Open()) return false;
        auto current = state_->context.MakeCurrent();
        if (!current) return false;
        alGetError();
        return state_->Handle(operation, fields, used);
    };
    if (!handle()) state_->Complete(std::string(fields[0]));
    return true;
}

void YurisAudio::Tick(uint32_t elapsed_ms) {
    if (!state_->context || state_->paused) return;
    auto current = state_->context.MakeCurrent();
    if (!current) return;
    bool gain_changed = false;
    for (auto &[name, channel] : state_->channels) {
        const auto fade = aetherkiri::yuris::AdvanceAudioFade(channel, elapsed_ms);
        gain_changed |= fade.gain_changed;
        auto &clip = channel.clip;
        if (!clip.source) continue;
        if (fade.completed && channel.stopping) clip.Stop();
        if (clip.started && !clip.paused && clip.Finished()) {
            if (channel.remaining > 1) {
                --channel.remaining;
                clip.Play(channel.restart);
            } else {
                clip.started = false;
                state_->Complete(channel.id);
            }
        }
    }
    for (auto &[name, channel] : state_->channels) {
        if (!channel.clip.source) continue;
        if (gain_changed) state_->Apply(name, channel);
        const auto level = channel.clip.Level();
        if (level == channel.last_level) continue;
        channel.last_level = level;
        const auto payload = channel.id + '\t' + std::to_string(level[0]) + '\t' + std::to_string(level[1]);
        engine_submit_platform_response(state_->engine, "yuris.audio.level", payload.c_str());
    }
}

void YurisAudio::SetPaused(bool paused) {
    state_->paused = paused;
    auto current = state_->context.MakeCurrent();
    if (!current) return;
    for (const auto &[name, channel] : state_->channels) {
        channel.clip.SetPaused(paused || channel.clip.paused);
    }
}

} // namespace aether::native_host
