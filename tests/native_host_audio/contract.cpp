#include "aether/native_host/runtime_audio.h"
#include "aether/native_host/runtime_session.h"
#include "engine_runtime_provider.h"

#include <nlohmann/json.hpp>

#include <algorithm>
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
    bool announced = false;
    bool drop_next_ack = false;
};

engine_result_t SetOption(void *runtime, const engine_option_t *option) {
    auto &fixture = *static_cast<Fixture *>(runtime);
    const std::string_view key(option->key_utf8);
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
        static_cast<Fixture *>(runtime)->response = std::string(operation) + ":" + argument;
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
    number(36 + 2 * samples, 4);
    file.write("WAVEfmt ", 8);
    number(16, 4);
    number(1, 2);
    number(1, 2);
    number(48000, 4);
    number(96000, 4);
    number(2, 2);
    number(16, 2);
    file.write("data", 4);
    number(2 * samples, 4);
    for (uint32_t i = 0; i < samples; ++i) number(i % 100 < 50 ? 1000 : 64536, 2);
    Check(file.good(), "write a finite WAV fixture");
}

Json Play(uint64_t id, const char *channel, const std::string &path, bool loop) {
    return {{"id", id}, {"action", "play"}, {"channel", channel}, {"path", path}, {"loop", loop ? 1 : 0}};
}

void Exercise(RuntimeSession &session, Fixture &fixture, const std::filesystem::path &wave) {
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
