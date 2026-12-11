#include "aether/native_host/runtime_audio.h"

#include "audio_mixer.h"

#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
#include "escude_audio.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
#include "yuris_audio.h"
#endif
#include "runtime_snapshot.h"
#include "wa2_audio_settings.h"
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
#include "advhd_audio_mixer.h"
#include <cmath>
#include <locale>
#include <sstream>
#endif

#include <nlohmann/json.hpp>

#include <algorithm>
#include <array>
#include <charconv>
#include <cmath>
#include <cstdlib>
#include <limits>
#include <optional>
#include <string>
#include <unordered_map>
#include <utility>

namespace aether::native_host {
namespace {

using Json = nlohmann::json;
using VoiceID = AudioMixer::VoiceID;

constexpr std::array<std::string_view, 7> kWa2Channels{
    "bgm0", "bgm1", "se0", "se1", "se2", "se3", "voice0"};
constexpr size_t kWa2Oneshots = 8;
constexpr size_t kMinoriSlots = 5;
constexpr size_t kRuntimeAudioSlots = 512;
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
    explicit State(engine_handle_t handle, std::string_view runtime)
        : engine(handle), wa2(runtime == "wa2"),
          runtime_audio(runtime == "bgi" || runtime == "kaguya" || runtime == "systemc" || runtime == "advhd"),
          systemc(runtime == "systemc"),
          mixer(runtime_audio && runtime != "advhd" ? kRuntimeAudioSlots * 2 : 32),
          runtime_audio_slots(runtime_audio ? kRuntimeAudioSlots : 0) {
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
        if (runtime == "advhd") advhd_audio = std::make_unique<AdvhdAudioMixer>();
#endif
        if (wa2 && !Wa2AudioSilent() && mixer.Open()) SetOption(engine, "wa2.audio.host", "1");
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
        if (runtime == "escude") escude = std::make_unique<EscudeAudio>(engine);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
        if (runtime == "yuris") yuris = std::make_unique<YurisAudio>(engine);
#endif
    }

    template <typename Operation>
    decltype(auto) WithRuntimeMixer(Operation apply) {
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
        if (advhd_audio) return apply(*advhd_audio);
#endif
        return apply(mixer);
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

    struct RuntimeAudioSlot {
        VoiceID current = 0;
        VoiceID retiring = 0;
        bool notify_complete = false;
    };

    struct RuntimeAudioPlay {
        int slot;
        std::string path;
        bool loop;
        float level;
        float pan;
        uint32_t fade_in;
    };

    void ReportRuntimeAudio(int slot, const char *result, const char *message = nullptr) const {
        auto response = std::string("result=") + result + "&slot=" + std::to_string(slot);
        if (message) response += std::string("&message=") + message;
        engine_submit_platform_response(engine, "runtime_audio", response.c_str());
    }

    void StartRuntimeAudio(const RuntimeAudioPlay &play, double seconds = 0) {
        auto &voice = runtime_audio_slots[play.slot];
        if (systemc) {
            voice.current = mixer.Play(play.path.c_str(), play.loop, play.level, play.pan, play.fade_in, seconds);
        } else {
            voice.current = WithRuntimeMixer([&](auto &selected) {
                return selected.Play(play.path.c_str(), play.loop, play.level, play.pan, play.fade_in);
            });
        }
        if (!voice.current) ReportRuntimeAudio(play.slot, "error");
        else voice.notify_complete = !play.loop;
    }

    void FlushRuntimeAudio(double seconds = 0) {
        if (!pending_runtime_audio) return;
        auto play = std::move(*pending_runtime_audio);
        pending_runtime_audio.reset();
        StartRuntimeAudio(play, seconds);
    }

    void PlayRuntimeAudio(const PlatformRequest &request) {
        FlushRuntimeAudio();
        std::array<std::string_view, 8> fields;
        const bool valid = AudioFields(request.argument, fields);
        const int slot = valid ? Number(fields[0], -1) : -1;
        if (slot < 0 || slot >= static_cast<int>(runtime_audio_slots.size())) {
            ReportRuntimeAudio(slot, "error");
            return;
        }
        auto &voice = runtime_audio_slots[slot];
        const float level = std::clamp(Number(fields[3]), 0, 100) / 100.0f;
        const float pan = std::clamp(Number(fields[4]), -100, 100) / 100.0f;
        const auto fade_in = std::max(0, Number(fields[6]));
        if (request.operation == "runtime_audio_gain") {
            WithRuntimeMixer([&](auto &selected) { selected.SetLevel(voice.current, level, pan, fade_in); });
            return;
        }
        WithRuntimeMixer([&](auto &selected) {
            selected.Stop(voice.retiring);
            selected.Stop(voice.current, std::max(0, Number(fields[7])));
        });
        voice.retiring = voice.current;
        voice.current = 0;
        voice.notify_complete = false;
        if (fields[1].empty()) return;
        const bool loop = fields[2] == "1";
        RuntimeAudioPlay play{slot, std::string(fields[1]), loop, level, pan, static_cast<uint32_t>(fade_in)};
        // SystemC restores a saved offset with a seek immediately after play.
        // Start at that offset before the audio thread sees the new track.
        if (systemc) pending_runtime_audio = std::move(play);
        else StartRuntimeAudio(play);
    }

    void PauseRuntimeAudio(std::string_view payload) {
        FlushRuntimeAudio();
        const auto separator = payload.find('\t');
        if (separator == std::string_view::npos) return;
        const int slot = Number(payload.substr(0, separator), -1);
        if (slot < 0 || slot >= static_cast<int>(runtime_audio_slots.size())) return;
        WithRuntimeMixer([&](auto &selected) {
            selected.SetVoicePaused(runtime_audio_slots[slot].current, payload.substr(separator + 1) == "1");
        });
    }

#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
    bool HandleAdvhdAudio(const PlatformRequest &request) {
        const bool seek = request.operation == "runtime_audio_seek";
        if (!advhd_audio || (!seek && request.operation != "runtime_audio_speed")) return false;
        const auto separator = request.argument.find('\t');
        const int slot = separator != std::string_view::npos
            ? Number(std::string_view(request.argument).substr(0, separator), -1) : -1;
        double value = 0;
        bool okay = false;
        if (slot >= 0 && slot < static_cast<int>(runtime_audio_slots.size())) {
            std::istringstream number(request.argument.substr(separator + 1));
            number.imbue(std::locale::classic());
            if ((number >> std::noskipws >> value) && number.eof() && std::isfinite(value)) {
                const auto voice = runtime_audio_slots[slot].current;
                okay = seek ? advhd_audio->Seek(voice, value) : advhd_audio->SetSpeed(voice, value);
            }
        }
        if (!okay) ReportRuntimeAudio(slot, "error", seek ? "invalid_audio_seek" : "invalid_audio_speed");
        return true;
    }
#endif

    void SeekRuntimeAudio(const std::string &payload) {
        const auto separator = payload.find('\t');
        if (separator != std::string::npos) {
            const auto slot = Number(std::string_view(payload).substr(0, separator), -1);
            const char *offset = payload.c_str() + separator + 1;
            char *end = nullptr;
            const auto seconds = std::strtod(offset, &end);
            if (end != offset && end == payload.data() + payload.size() &&
                std::isfinite(seconds) && seconds >= 0 &&
                slot >= 0 && static_cast<size_t>(slot) < runtime_audio_slots.size()) {
                if (pending_runtime_audio && pending_runtime_audio->slot == slot) {
                    FlushRuntimeAudio(seconds);
                    return;
                }
                FlushRuntimeAudio();
                if (mixer.Seek(runtime_audio_slots[slot].current, seconds)) return;
            }
        }
        FlushRuntimeAudio();
        engine_submit_platform_response(engine, "runtime_audio", "result=error&message=invalid_audio_seek");
    }

    void PollRuntimeAudio() {
        for (size_t slot = 0; slot < runtime_audio_slots.size(); ++slot) {
            auto &voice = runtime_audio_slots[slot];
            if (!voice.notify_complete || WithRuntimeMixer([&](auto &selected) { return selected.Playing(voice.current); })) continue;
            voice.current = 0;
            voice.notify_complete = false;
            ReportRuntimeAudio(static_cast<int>(slot), "complete");
        }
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
    bool runtime_audio;
    bool systemc;
    bool paused = false;
    AudioMixer mixer;
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
    std::unique_ptr<AdvhdAudioMixer> advhd_audio;
#endif
    std::vector<RuntimeAudioSlot> runtime_audio_slots;
    std::optional<RuntimeAudioPlay> pending_runtime_audio;
    std::array<VoiceID, kMinoriSlots> minori{};
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
    std::unique_ptr<EscudeAudio> escude;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    std::unique_ptr<YurisAudio> yuris;
#endif
    VoiceID retiring_bgm = 0;
    std::string bgm_name;
    std::array<Wa2Channel, kWa2Channels.size() + kWa2Oneshots> wa2_channels{};
    std::unordered_map<uint64_t, Wa2Event> events;
    uint64_t active_ms = 0;
    size_t oneshot = 0;
    std::vector<char> snapshot = std::vector<char>(4096);
};

std::unique_ptr<RuntimeAudio> RuntimeAudio::Create(engine_handle_t engine, std::string_view runtime) {
    bool supported = runtime == "minori" || runtime == "wa2" || runtime == "bgi" ||
                     runtime == "kaguya" || runtime == "systemc";
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
    supported = supported || runtime == "escude";
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    supported = supported || runtime == "yuris";
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
    supported = supported || runtime == "advhd";
#endif
    if (!engine || !supported) return {};
    return std::unique_ptr<RuntimeAudio>(new RuntimeAudio(engine, runtime));
}

RuntimeAudio::RuntimeAudio(engine_handle_t engine, std::string_view runtime)
    : state_(std::make_unique<State>(engine, runtime)) {}
RuntimeAudio::~RuntimeAudio() = default;

bool RuntimeAudio::Handle(const PlatformRequest &request) {
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
    if (state_->escude) {
        if (request.operation != "escude.audio") return false;
        state_->escude->Handle(request.argument);
        return true;
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (state_->yuris) return state_->yuris->Handle(request);
#endif
    if (state_->runtime_audio) {
        if (request.operation == "runtime_audio" || request.operation == "runtime_audio_gain") {
            state_->PlayRuntimeAudio(request);
            return true;
        }
        if (request.operation == "runtime_audio_pause") {
            state_->PauseRuntimeAudio(request.argument);
            return true;
        }
        if (state_->systemc && request.operation == "runtime_audio_seek") {
            state_->SeekRuntimeAudio(request.argument);
            return true;
        }
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD_AUDIO)
        if (state_->HandleAdvhdAudio(request)) return true;
#endif
        return false;
    }
    if (state_->wa2 || request.operation != "minori_audio") return false;
    state_->PlayMinori(request.argument);
    return true;
}

void RuntimeAudio::Tick(uint32_t elapsed_ms) {
    state_->FlushRuntimeAudio();
    if (state_->paused) return;
    state_->WithRuntimeMixer([&](auto &selected) { selected.Tick(elapsed_ms); });
    if (state_->wa2) state_->PollWa2(elapsed_ms);
    if (state_->runtime_audio) state_->PollRuntimeAudio();
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
    if (state_->escude) state_->escude->Tick();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (state_->yuris) state_->yuris->Tick(elapsed_ms);
#endif
}

void RuntimeAudio::SetPaused(bool paused) {
    state_->paused = paused;
    state_->WithRuntimeMixer([&](auto &selected) { selected.SetPaused(paused); });
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
    if (state_->escude) state_->escude->SetPaused(paused);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (state_->yuris) state_->yuris->SetPaused(paused);
#endif
}

} // namespace aether::native_host
