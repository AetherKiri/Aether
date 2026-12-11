#include "aether/native_host/runtime_audio.h"
#include "aether/native_host/runtime_session.h"
#include "engine_runtime_provider.h"

#include <SDL_mixer.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <thread>

namespace {

using aether::native_host::RuntimeAudio;
using aether::native_host::RuntimeSession;
using Json = nlohmann::json;
using namespace std::chrono_literals;

struct Fixture {
    Json events = Json::array();
    std::vector<uint64_t> acknowledgements;
    std::string response;
    std::vector<std::string> yuris_responses;
    std::string silent_option;
    bool announced = false;
    bool drop_next_ack = false;
};

engine_result_t SetOption(void *runtime, const engine_option_t *option) {
    auto &fixture = *static_cast<Fixture *>(runtime);
    const std::string_view key(option->key_utf8);
    if (key == "wa2.audio.silent") fixture.silent_option = option->value_utf8;
    if (key == "wa2.audio.host") fixture.announced = std::string_view(option->value_utf8) == "1";
    if (key == "wa2.audio.finished") {
        const auto id = std::stoull(option->value_utf8);
        fixture.acknowledgements.push_back(id);
        if (fixture.drop_next_ack) {
            fixture.drop_next_ack = false;
        } else {
            const auto match = std::find_if(fixture.events.begin(), fixture.events.end(),
                [id](const Json &event) { return event.at("id") == id; });
            if (match != fixture.events.end()) fixture.events.erase(match);
        }
    }
    return ENGINE_RESULT_OK;
}

engine_result_t GetSnapshot(void *runtime, char *out, uint32_t capacity, uint32_t *written) {
    const auto &fixture = *static_cast<Fixture *>(runtime);
    // Pad the snapshot so the host has to retry a truncated provider result.
    const auto json = Json{{"pendingAudio", fixture.events}, {"story", std::string(6000, 'a')}}.dump();
    const auto count = std::min(json.size(), static_cast<size_t>(capacity - 1));
    std::memcpy(out, json.data(), count);
    out[count] = '\0';
    *written = static_cast<uint32_t>(count);
    return ENGINE_RESULT_OK;
}

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

engine_runtime_provider_v1_t MakeFixtureProvider(Fixture &fixture) {
    engine_runtime_provider_v1_t provider{};
    provider.struct_size = sizeof(provider);
    provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    provider.runtime_id_utf8 = "host-audio-fixture";
    provider.display_name_utf8 = "Native host audio fixture";
    provider.provider_user_data = &fixture;
    provider.probe = [](void *, const char *) { return 100; };
    provider.create = [](void *data, const engine_runtime_host_v1_t *, const engine_create_desc_t *, void **result) {
        *result = data;
        return ENGINE_RESULT_OK;
    };
    provider.destroy = [](void *) {};
    provider.open_game = [](void *, const char *, const char *) { return ENGINE_RESULT_OK; };
    provider.tick = [](void *, uint32_t) { return ENGINE_RESULT_OK; };
    provider.set_option = SetOption;
    provider.get_plugin_debug_info = GetSnapshot;
    provider.submit_platform_response = [](void *runtime, const char *operation, const char *argument) {
        auto &fixture = *static_cast<Fixture *>(runtime);
        fixture.response = std::string(operation) + ":" + argument;
        if (std::string_view(operation).find("yuris.audio.") == 0) {
            fixture.yuris_responses.push_back(fixture.response);
        }
        return ENGINE_RESULT_OK;
    };
    return provider;
}

void WriteWave(const std::filesystem::path &path) {
    std::ofstream file(path, std::ios::binary);
    const auto number = [&](uint32_t value, int bytes) {
        for (int i = 0; i < bytes; ++i) file.put(static_cast<char>((value >> (8 * i)) & 0xff));
    };
    constexpr uint32_t samples = 12000;
    file.write("RIFF", 4);
    number(36 + 4 * samples, 4);
    file.write("WAVEfmt ", 8);
    number(16, 4);
    number(1, 2);
    number(2, 2);
    number(48000, 4);
    number(192000, 4);
    number(4, 2);
    number(16, 2);
    file.write("data", 4);
    number(4 * samples, 4);
    for (uint32_t i = 0; i < samples; ++i) {
        const auto marker = 1000 * (i / 4000 + 1);
        number(marker, 2);
        number(marker, 2);
    }
    Check(file.good(), "write a finite WAV fixture");
}

Json Play(uint64_t id, const char *channel, const std::string &path, bool loop) {
    return {{"id", id}, {"action", "play"}, {"channel", channel}, {"path", path}, {"loop", loop ? 1 : 0}};
}

class CaptureAudio {
public:
    CaptureAudio() { Mix_SetPostMix(Record, this); }
    ~CaptureAudio() { Mix_SetPostMix(nullptr, nullptr); }

    void WaitFor(size_t count) {
        const auto timeout = std::chrono::steady_clock::now() + 2s;
        while (Count() < count && std::chrono::steady_clock::now() < timeout) {
            std::this_thread::sleep_for(5ms);
        }
        Check(Count() >= count, "capture decoded PCM from the dummy audio device");
    }

    size_t Count() const { return size_.load(std::memory_order_acquire); }
    int16_t operator[](size_t index) const { return samples_[index]; }

private:
    static void SDLCALL Record(void *data, Uint8 *buffer, int bytes) {
        auto &capture = *static_cast<CaptureAudio *>(data);
        auto index = capture.size_.load(std::memory_order_relaxed);
        for (int i = 0; i + 3 < bytes && index < capture.samples_.size(); i += 4) {
            int16_t sample;
            std::memcpy(&sample, buffer + i, sizeof(sample));
            if (sample) capture.samples_[index++] = sample;
        }
        capture.size_.store(index, std::memory_order_release);
    }

    std::array<int16_t, 13000> samples_{};
    std::atomic<size_t> size_{0};
};

void ExerciseSystemC(RuntimeAudio &audio, Fixture &fixture, const std::filesystem::path &wave) {
    const auto play = [&](bool loop) {
        const auto command = "3\t" + wave.u8string() + (loop ? "\t1" : "\t0") +
            "\t100\t0\ttrack\t0\t0";
        Check(audio.Handle({"runtime_audio", command}), "play a SystemC clip");
    };
    const auto stop = [&] {
        Check(audio.Handle({"runtime_audio", "3\t\t0\t100\t0\t\t0\t0"}), "stop the SystemC clip");
    };
    const auto seek = [&](const char *command) {
        Check(audio.Handle({"runtime_audio_seek", command}), "consume a SystemC seek request");
    };
    const auto pause = [&](bool paused) {
        Check(audio.Handle({"runtime_audio_pause", paused ? "3\t1" : "3\t0"}), "pause or resume a SystemC clip");
    };

    fixture.response.clear();
    play(true);
    audio.Tick(0);
    stop();
    {
        CaptureAudio capture;
        play(true);
        seek("3\t0.4375");
        audio.Tick(0);
        capture.WaitFor(13000);
        Check(capture[0] == 3000 && capture[2999] == 3000 && capture[3000] == 1000 &&
              capture[7000] == 2000 && capture[11000] == 3000,
              "start at the saved loop offset and play past the original beginning");
    }

    pause(true);
    {
        CaptureAudio capture;
        seek("3\t0.0625");
        std::this_thread::sleep_for(50ms);
        Check(capture.Count() == 0, "keep a seek individually paused");
        pause(false);
        capture.WaitFor(1001);
        Check(capture[0] == 1000 && capture[999] == 1000 && capture[1000] == 2000,
              "seek relative to the original clip after a prior loop seek");
    }
    stop();

    {
        CaptureAudio capture;
        play(false);
        seek("3\t0.125");
        capture.WaitFor(6000);
        Check(capture[0] == 2000 && capture[2000] == 3000 && capture[5999] == 3000,
              "resume the finite clip at the saved frame");
        const auto timeout = std::chrono::steady_clock::now() + 2s;
        while (fixture.response.empty() && std::chrono::steady_clock::now() < timeout) {
            std::this_thread::sleep_for(5ms);
            audio.Tick(5);
        }
        Check(capture.Count() == 6000, "finish the finite clip at its original end");
    }
    Check(fixture.response == "runtime_audio:result=complete&slot=3", "acknowledge a restored finite clip");
    fixture.response.clear();
    play(false);
    seek("3\t0.25");
    audio.Tick(0);
    Check(fixture.response == "runtime_audio:result=complete&slot=3", "complete a seek at the end of a finite clip");
    fixture.response.clear();
    audio.Tick(0);
    Check(fixture.response.empty(), "deliver the seek completion once");
    seek("3\tnan");
    Check(fixture.response == "runtime_audio:result=error&message=invalid_audio_seek", "reject an invalid seek");
}

void ExerciseEscude(RuntimeAudio &audio, Fixture &fixture, const std::filesystem::path &wave) {
    const auto request = [&](std::string_view operation, const std::filesystem::path &path,
                             bool loop, int offset) {
        const auto payload = "255\t" + std::string(operation) + "\t" + path.u8string() +
            "\t84\t-20\t150\t" + (loop ? "1" : "0") + "\t70\t" + std::to_string(offset);
        Check(audio.Handle({"escude.audio", payload}), "consume an Escu:de audio command");
    };
    fixture.response.clear();
    request("load", wave, false, 0);
    Check(fixture.response.empty(), "decode the Escu:de WAV clip");

    request("play", wave, true, 80);
    std::this_thread::sleep_for(350ms);
    audio.Tick(350);
    Check(fixture.response.empty(), "keep a loop with offset active");
    request("stop", wave, false, 0);

    request("play", wave, false, 20);
    request("pause", wave, false, 20);
    audio.SetPaused(true);
    audio.SetPaused(false);
    std::this_thread::sleep_for(350ms);
    audio.Tick(350);
    Check(fixture.response.empty(), "keep an Escu:de channel individually paused");
    request("seek", wave, false, 120);
    request("resume", wave, false, 120);
    for (const auto timeout = std::chrono::steady_clock::now() + 2s;
        fixture.response.empty() && std::chrono::steady_clock::now() < timeout;) {
        std::this_thread::sleep_for(10ms);
        audio.Tick(10);
    }
    Check(fixture.response == "escude.audio.complete:255", "complete the Escu:de channel");
    fixture.response.clear();
    audio.Tick(25);
    Check(fixture.response.empty(), "deliver each Escu:de completion once");
    request("free", wave, false, 0);
    const auto missing = wave.parent_path() / "missing.ogg";
    request("load", missing, false, 0);
    Check(fixture.response == "escude.audio.error:" + missing.u8string(),
          "report the Escu:de decode error with its path");
}

void ExerciseYuris(RuntimeAudio &audio, Fixture &fixture, const std::filesystem::path &wave) {
    const std::string channel = "BGM/Lead";
    const auto fields = channel + '\t' + wave.u8string() + "\t2\t256\t256\t256\t0\t1\t0\t40";
    const auto count = [&](const char *receipt) {
        return std::count(fixture.yuris_responses.begin(), fixture.yuris_responses.end(), receipt);
    };
    const auto tick = [&](int rounds) {
        for (int i = 0; i < rounds; ++i) {
            std::this_thread::sleep_for(10ms);
            audio.Tick(10);
        }
    };
    Check(audio.Handle({"yuris.audio.load", fields}), "load the YU-RIS channel");
    Check(audio.Handle({"yuris.audio.play", fields}), "play the YU-RIS channel");
    tick(5);
    Check(std::any_of(fixture.yuris_responses.begin(), fixture.yuris_responses.end(),
        [](const auto &receipt) { return receipt.find("yuris.audio.level:BGM/Lead\t") == 0 &&
            receipt != "yuris.audio.level:BGM/Lead\t0\t0"; }),
        "measure the decoded YU-RIS signal");
    Check(audio.Handle({"yuris.audio.update", "BGM/\t\t0\t0\t256\t256\t20\t1"}),
        "fade out the YU-RIS parent group");
    tick(3);
    Check(fixture.response == "yuris.audio.level:BGM/Lead\t0\t0",
        "the parent group's fade silences the child level");
    Check(audio.Handle({"yuris.audio.pause", "BGM/\t1"}), "pause all children within the YU-RIS group");
    audio.SetPaused(true);
    audio.SetPaused(false);
    tick(30);
    Check(count("yuris.audio.ended:BGM/Lead") == 0, "global resume keeps the child paused");
    Check(audio.Handle({"yuris.audio.pause", "BGM/\t0"}), "resume the YU-RIS channel group");
    tick(70);
    Check(count("yuris.audio.ended:BGM/Lead") == 1, "complete two passes with their restart point");
    Check(audio.Handle({"yuris.audio.stop", "BGM/"}), "remove the YU-RIS group and child");
    Check(audio.Handle({"yuris.audio.reset", ""}), "reset the YU-RIS channels");
}

void Exercise(RuntimeSession &session, Fixture &fixture, const std::filesystem::path &wave) {
    const auto configure = [&] {
        Check(aether::native_host::ConfigureStandaloneRuntime(session.handle(), "wa2", nullptr) == ENGINE_RESULT_OK,
              "configure WA2 audio before playback");
    };
    SDL_setenv("AETHER_WA2_SILENT", "1", 1);
    configure();
    {
        auto silent = RuntimeAudio::Create(session.handle(), "wa2");
        Check(fixture.silent_option == "1" && !fixture.announced && !Mix_QuerySpec(nullptr, nullptr, nullptr),
              "silent WA2 sets the provider option without opening or announcing a live output");
    }
    SDL_setenv("AETHER_WA2_SILENT", "true", 1);
    configure();
    Check(fixture.silent_option == "0", "only the exact WA2 silent setting suppresses audio");
    auto audio = RuntimeAudio::Create(session.handle(), "wa2");
    Check(fixture.announced, "announce a live audio device");
    fixture.events.push_back(Play(1, "voice0", wave.u8string(), false));
    audio->Tick(1);
    audio->SetPaused(true);
    std::this_thread::sleep_for(350ms);
    audio->Tick(350);
    Check(fixture.acknowledgements.empty(), "keep a paused finite voice pending");
    audio->SetPaused(false);
    for (const auto timeout = std::chrono::steady_clock::now() + 2s;
        fixture.acknowledgements.empty() && std::chrono::steady_clock::now() < timeout;) {
        std::this_thread::sleep_for(10ms);
        audio->Tick(10);
    }
    Check(fixture.acknowledgements == std::vector<uint64_t>{1}, "acknowledge a finite voice exactly once");

    fixture.drop_next_ack = true;
    fixture.events.push_back(Play(2, "bgm1", wave.u8string(), true));
    audio->Tick(1);
    audio->Tick(300);
    Check(fixture.acknowledgements == std::vector<uint64_t>{1, 2}, "acknowledge a loop on consumption");
    audio->Tick(200);
    Check(fixture.acknowledgements == std::vector<uint64_t>{1, 2, 2}, "retry a dropped acknowledgement");
    fixture.events.push_back({{"id", 3}, {"action", "stop"}, {"channel", "bgm"}, {"fade", 3}});
    fixture.events.push_back(Play(4, "voice0", (wave.parent_path() / "missing.ogg").u8string(), false));
    audio->Tick(10);
    audio->Tick(50);
    Check(fixture.acknowledgements == std::vector<uint64_t>{1, 2, 2, 3, 4}, "stop group and retire undecodable voice");
    audio.reset();

    audio = RuntimeAudio::Create(session.handle(), "minori");
    Check(audio->Handle({"minori_audio", "0\t" + wave.u8string() + "\t1\t90\t-20\tbgm\t50\t100"}),
          "consume a Minori platform audio request");
    Check(fixture.response.empty(), "reopen the mixer and play a Minori track");
    Check(!audio->Handle({"minori_movie", ""}), "leave non-audio platform requests to the host");
    audio->Handle({"minori_audio", "4\t" + (wave.parent_path() / "missing.ogg").u8string() + "\t0\t90\t0\tvoice\t0\t0"});
    Check(fixture.response == "minori_audio:result=error&slot=4&message=audio_playback_failed",
          "return the existing Minori audio error payload");

    audio.reset();
    for (const auto *runtime : {"bgi", "kaguya"}) {
        fixture.response.clear();
        audio = RuntimeAudio::Create(session.handle(), runtime);
        const auto effect = "511\t" + wave.u8string() + "\t0\t84\t20\teffect\t10\t0";
        Check(audio->Handle({"runtime_audio", effect}), "play the highest runtime audio slot");
        Check(audio->Handle({"runtime_audio_pause", "511\t1"}), "pause one runtime audio slot");
        audio->SetPaused(true);
        audio->SetPaused(false);
        std::this_thread::sleep_for(350ms);
        audio->Tick(350);
        Check(fixture.response.empty(), "game pause and resume preserve the paused runtime audio channel");
        Check(audio->Handle({"runtime_audio_gain", effect}), "change runtime audio channel gain and pan");
        Check(audio->Handle({"runtime_audio_pause", "511\t0"}), "resume one runtime audio slot");
        for (const auto timeout = std::chrono::steady_clock::now() + 2s;
            fixture.response.empty() && std::chrono::steady_clock::now() < timeout;) {
            std::this_thread::sleep_for(10ms);
            audio->Tick(10);
        }
        Check(fixture.response == "runtime_audio:result=complete&slot=511", "complete a finite runtime audio clip");
        const auto missing = "511\t" + (wave.parent_path() / "missing.ogg").u8string() + "\t0\t84\t0\teffect\t0\t0";
        audio->Handle({"runtime_audio", missing});
        Check(fixture.response == "runtime_audio:result=error&slot=511", "release runtime audio wait on an open error");
        audio.reset();
    }
    audio = RuntimeAudio::Create(session.handle(), "systemc");
    Check(bool(audio), "create the SystemC audio adapter");
    ExerciseSystemC(*audio, fixture, wave);
    audio.reset();
    audio = RuntimeAudio::Create(session.handle(), "escude");
    if (audio) ExerciseEscude(*audio, fixture, wave);
    audio.reset();
    audio = RuntimeAudio::Create(session.handle(), "yuris");
    if (audio) ExerciseYuris(*audio, fixture, wave);
}

} // namespace

int main() {
    try {
        const auto scratch = std::filesystem::temp_directory_path() /
            ("aether-audio-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        Check(std::filesystem::create_directory(scratch), "create a disposable audio test directory");
        struct Scratch {
            std::filesystem::path path;
            ~Scratch() {
                std::error_code error;
                std::filesystem::remove_all(path, error);
            }
        } cleanup{scratch};
        const auto wave = scratch / "fixture.wav";
        WriteWave(wave);
        Fixture fixture;
        const auto provider = MakeFixtureProvider(fixture);
        Check(engine_register_runtime_provider(&provider) == ENGINE_RESULT_OK, "register audio fixture");
        RuntimeSession session;
        engine_create_desc_t description{};
        description.struct_size = sizeof(description);
        description.api_version = ENGINE_API_VERSION;
        Check(session.Create(description) == ENGINE_RESULT_OK, "create test session");
        const engine_option_t runtime{"runtime", "host-audio-fixture"};
        Check(engine_set_option(session.handle(), &runtime) == ENGINE_RESULT_OK &&
              engine_open_game(session.handle(), scratch.u8string().c_str(), nullptr) == ENGINE_RESULT_OK,
              "open the fixture provider");
        Exercise(session, fixture, wave);
        Check(session.Close() == ENGINE_RESULT_OK, "close the fixture session");
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
