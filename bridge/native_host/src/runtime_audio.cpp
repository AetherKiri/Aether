#include "aether/native_host/runtime_audio.h"

#include "audio_mixer.h"
#include "runtime_snapshot.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <charconv>
#include <limits>
#include <string>
#include <unordered_map>

namespace aether::native_host {
namespace {

using Json = nlohmann::json;
using VoiceID = AudioMixer::VoiceID;

constexpr std::array<std::string_view, 7> kWa2Channels{
    "bgm0", "bgm1", "se0", "se1", "se2", "se3", "voice0"};
constexpr size_t kWa2Oneshots = 8;
constexpr size_t kMinoriSlots = 5;
constexpr uint32_t kAckDelayMs = 500;
constexpr unsigned kAckRetries = 5;

bool AudioFields(std::string_view text, std::array<std::string_view, 8> &fields) {
    for (size_t i = 0; i + 1 < fields.size(); ++i) {
        const auto separator = text.find('\t');
        if (separator == std::string_view::npos) return false;
        fields[i] = text.substr(0, separator);
        text.remove_prefix(separator + 1);
    }
    fields.back() = text;
    return text.find('\t') == std::string_view::npos;
}

int Number(std::string_view text, int fallback = 0) {
    int value = 0;
    const auto end = text.data() + text.size();
    const auto parsed = std::from_chars(text.data(), end, value);
    return parsed.ec == std::errc{} && parsed.ptr == end ? value : fallback;
}

void SetOption(engine_handle_t engine, const char *key, const char *value) {
    const engine_option_t option{key, value};
    engine_set_option(engine, &option);
}

} // namespace

struct RuntimeAudio::State {
    explicit State(engine_handle_t handle, bool mode) : engine(handle), wa2(mode) {
        if (wa2 && mixer.Open()) SetOption(engine, "wa2.audio.host", "1");
    }

    void PlayMinori(std::string_view payload) {
        std::array<std::string_view, 8> fields;
        const bool split = AudioFields(payload, fields);
        const int slot = split ? Number(fields[0], -1) : -1;
        if (slot < 0 || slot >= static_cast<int>(kMinoriSlots)) {
            ReportMinoriError(slot);
            return;
        }
        const float level = std::clamp(Number(fields[3]), 0, 100) / 100.0f;
        const float pan = std::clamp(Number(fields[4]), -100, 100) / 100.0f;
        const uint32_t fade_in = std::max(0, Number(fields[6]));
        const uint32_t fade_out = std::max(0, Number(fields[7]));
        auto &voice = minori[slot];
        if (slot == 0 && mixer.Playing(voice) && !fields[1].empty() && bgm_name == fields[5]) {
            mixer.SetLevel(voice, level, pan, fade_in);
            return;
        }
        if (slot == 0) {
            mixer.Stop(retiring_bgm);
            mixer.Stop(voice, fade_out);
            retiring_bgm = voice;
            bgm_name = fields[5];
        } else {
            mixer.Stop(voice);
        }
        voice = 0;
        if (fields[1].empty()) return;
        const std::string path(fields[1]);
        voice = mixer.Play(path.c_str(), fields[2] == "1", level, pan, slot == 0 ? fade_in : 0);
        if (!voice) ReportMinoriError(slot);
    }

    void ReportMinoriError(int slot) const {
        const auto error = "result=error&slot=" + std::to_string(slot) + "&message=audio_playback_failed";
        engine_submit_platform_response(engine, "minori_audio", error.c_str());
    }

    struct Wa2Channel {
        VoiceID voice = 0;
        uint64_t pending = 0;
    };

    struct Wa2Event {
        uint64_t retry_at = 0;
        unsigned retries = 0;
        bool ack_sent = false;
        bool seen = false;
    };

    void Acknowledge(uint64_t id) {
        if (!id) return;
        const auto found = events.find(id);
        if (found == events.end() || found->second.ack_sent) return;
        SetOption(engine, "wa2.audio.finished", std::to_string(id).c_str());
        found->second.ack_sent = true;
        found->second.retry_at = active_ms + kAckDelayMs;
    }

    void Retire(Wa2Channel &channel) {
        mixer.Stop(channel.voice);
        Acknowledge(channel.pending);
        channel = {};
    }

    void HandleWa2Event(const Json &event, uint64_t id) {
        const auto action = event.value("action", std::string{});
        const auto name = event.value("channel", std::string{});
        const int64_t fade_frames = std::max<int64_t>(0, event.value("fade", 0));
        const auto fade_ms = static_cast<uint32_t>(
            std::min<int64_t>(fade_frames * 1000 / 60, std::numeric_limits<uint32_t>::max()));
        const float gain = std::clamp(event.value("volume", 255) / 256.0f, 0.0f, 1.0f);
        const auto slot = std::find(kWa2Channels.begin(), kWa2Channels.end(), name);
        if (action == "play") {
            size_t index = static_cast<size_t>(slot - kWa2Channels.begin());
            if (name == "se_oneshot") {
                index = kWa2Channels.size() + oneshot;
                oneshot = (oneshot + 1) % kWa2Oneshots;
            } else if (slot == kWa2Channels.end()) {
                Acknowledge(id);
                return;
            }
            auto &channel = wa2_channels[index];
            Retire(channel);
            const bool loop = event.value("loop", 0) != 0;
            const auto path = event.value("path", std::string{});
            channel.voice = mixer.Play(path.c_str(), loop, gain, 0, fade_ms);
            if (loop || !channel.voice) Acknowledge(id);
            else channel.pending = id;
        } else if (action == "stop" || action == "volume") {
            for (size_t index = 0; index < wa2_channels.size(); ++index) {
                const bool matches = index < kWa2Channels.size()
                    ? kWa2Channels[index] == name || (name == "bgm" && index < 2)
                    : name == "se_oneshot";
                if (!matches) continue;
                auto &channel = wa2_channels[index];
                if (action == "volume") mixer.SetLevel(channel.voice, gain, 0, fade_ms);
                else if (!fade_ms) Retire(channel);
                else mixer.Stop(channel.voice, fade_ms);
            }
            Acknowledge(id);
        }
    }

    void PollWa2(uint32_t elapsed_ms) {
        active_ms += elapsed_ms;
        const auto state = ReadPluginSnapshot(engine, snapshot);
        if (!state.is_object()) return;
        const auto pending = state.find("pendingAudio");
        if (pending == state.end() || !pending->is_array()) return;

        for (auto &entry : events) entry.second.seen = false;
        for (const auto &audio : *pending) {
            if (!audio.is_object()) continue;
            const auto id = audio.value("id", uint64_t{0});
            if (!id) continue;
            auto [event, added] = events.try_emplace(id);
            event->second.seen = true;
            if (added) HandleWa2Event(audio, id);
        }
        for (auto &channel : wa2_channels) {
            if (channel.voice && !mixer.Playing(channel.voice)) Retire(channel);
        }
        for (auto it = events.begin(); it != events.end();) {
            auto &event = it->second;
            if (!event.seen) {
                it = events.erase(it);
                continue;
            }
            if (event.ack_sent && active_ms >= event.retry_at && event.retries < kAckRetries) {
                SetOption(engine, "wa2.audio.finished", std::to_string(it->first).c_str());
                ++event.retries;
                event.retry_at = active_ms + kAckDelayMs;
            }
            ++it;
        }
    }

    engine_handle_t engine;
    bool wa2;
    bool paused = false;
    AudioMixer mixer;
    std::array<VoiceID, kMinoriSlots> minori{};
    VoiceID retiring_bgm = 0;
    std::string bgm_name;
    std::array<Wa2Channel, kWa2Channels.size() + kWa2Oneshots> wa2_channels{};
    std::unordered_map<uint64_t, Wa2Event> events;
    uint64_t active_ms = 0;
    size_t oneshot = 0;
    std::vector<char> snapshot = std::vector<char>(4096);
};

std::unique_ptr<RuntimeAudio> RuntimeAudio::Create(engine_handle_t engine, std::string_view runtime) {
    if (!engine || (runtime != "minori" && runtime != "wa2")) return {};
    return std::unique_ptr<RuntimeAudio>(new RuntimeAudio(engine, runtime == "wa2"));
}

RuntimeAudio::RuntimeAudio(engine_handle_t engine, bool wa2) : state_(std::make_unique<State>(engine, wa2)) {}
RuntimeAudio::~RuntimeAudio() = default;

bool RuntimeAudio::Handle(const PlatformRequest &request) {
    if (state_->wa2 || request.operation != "minori_audio") return false;
    state_->PlayMinori(request.argument);
    return true;
}

void RuntimeAudio::Tick(uint32_t elapsed_ms) {
    if (state_->paused) return;
    state_->mixer.Tick(elapsed_ms);
    if (state_->wa2) state_->PollWa2(elapsed_ms);
}

void RuntimeAudio::SetPaused(bool paused) {
    state_->paused = paused;
    state_->mixer.SetPaused(paused);
}

} // namespace aether::native_host
