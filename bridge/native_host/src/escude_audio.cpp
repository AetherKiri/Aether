#include "escude_audio.h"
#include "clip_playback.h"

#include <algorithm>
#include <array>
#include <charconv>
#include <string>

namespace aether::native_host {
namespace {

using Fields = std::array<std::string_view, 9>;

bool Split(std::string_view remaining, Fields &fields) {
    for (auto &field : fields) {
        const auto end = remaining.find('\t');
        field = remaining.substr(0, end);
        if (end == std::string_view::npos) return &field == &fields.back();
        remaining.remove_prefix(end + 1);
    }
    return true;
}

int Number(std::string_view text, int fallback = 0) {
    if (text.empty()) return fallback;
    int value;
    const auto result = std::from_chars(text.data(), text.data() + text.size(), value);
    return result.ec == std::errc{} && result.ptr == text.data() + text.size() ? value : fallback;
}

} // namespace

struct EscudeAudio::State {
    explicit State(engine_handle_t handle) : engine(handle) {}

    ~State() {
        auto current = context.MakeCurrent();
        if (current) for (auto &channel : channels) channel.Release();
    }

    engine_handle_t engine;
    ClipAudioContext context;
    std::array<ClipPlayback, 256> channels;
    bool paused = false;
};

EscudeAudio::EscudeAudio(engine_handle_t engine) : state_(std::make_unique<State>(engine)) {}
EscudeAudio::~EscudeAudio() = default;

void EscudeAudio::Handle(std::string_view payload) {
    Fields fields{};
    const bool valid = Split(payload, fields);
    const auto handle = [&] {
        if (!valid) return false;
        const int index = Number(fields[0], -1);
        if (index < 0 || index >= static_cast<int>(state_->channels.size())) return false;
        const auto operation = fields[1];
        auto &channel = state_->channels[index];
        if (operation == "free" && !channel.source) return true;
        if (!state_->context.Open()) return false;
        auto current = state_->context.MakeCurrent();
        if (!current) return false;
        alGetError();
        if (operation == "free") {
            channel.Release();
            return true;
        }
        if (operation == "load") {
            channel.Release();
            if (!channel.Load(std::string(fields[2]).c_str())) return false;
        }
        if (!channel.source) return false;
        channel.SetControls(std::clamp(Number(fields[3]) / 100.0f, 0.0f, 1.0f),
            std::clamp(Number(fields[4]) / 100.0f, -1.0f, 1.0f),
            std::clamp(Number(fields[5], 100) / 100.0f, 0.01f, 10.0f));
        channel.SetLoopStart(Number(fields[7]));
        channel.SetLooping(Number(fields[6]) != 0);
        if (operation == "play") {
            channel.Play(Number(fields[8]));
            channel.SetPaused(state_->paused);
        } else if (operation == "stop") {
            channel.Stop();
        } else if (operation == "pause" || operation == "resume") {
            channel.paused = operation == "pause";
            channel.SetPaused(state_->paused || channel.paused);
        } else if (operation == "seek") {
            channel.Seek(Number(fields[8]));
        }
        return alGetError() == AL_NO_ERROR;
    };

    if (!handle()) {
        const std::string path(fields[2]);
        engine_submit_platform_response(state_->engine, "escude.audio.error", path.c_str());
    }
}

void EscudeAudio::Tick() {
    if (!state_->context || state_->paused) return;
    auto current = state_->context.MakeCurrent();
    if (!current) return;
    for (size_t i = 0; i < state_->channels.size(); ++i) {
        auto &channel = state_->channels[i];
        if (!channel.started || channel.paused) continue;
        if (!channel.Finished()) continue;
        channel.started = false;
        const auto id = std::to_string(i);
        engine_submit_platform_response(state_->engine, "escude.audio.complete", id.c_str());
    }
}

void EscudeAudio::SetPaused(bool paused) {
    state_->paused = paused;
    if (!state_->context) return;
    auto current = state_->context.MakeCurrent();
    if (!current) return;
    for (const auto &channel : state_->channels) channel.SetPaused(paused || channel.paused);
}

} // namespace aether::native_host
