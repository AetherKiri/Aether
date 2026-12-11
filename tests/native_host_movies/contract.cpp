#include "aether/native_host/runtime_movies.h"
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

namespace {

using aether::native_host::RuntimeMovies;
using aether::native_host::RuntimeSession;
void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void WriteFixture(const std::filesystem::path &path) {
    std::ofstream output(path, std::ios::binary);
    output << "YUV4MPEG2 W4 H4 F25:1 Ip A1:1 C420\n";
    for (int frame = 0; frame < 10; ++frame) {
        output << "FRAME\n" << std::string(16, static_cast<char>(48 + frame));
        output << std::string(8, static_cast<char>(128));
    }
    Check(static_cast<bool>(output), "write the silent test clip");
}

struct ProviderState {
    std::string movie;
    bool waiting = false;
    std::string response;
};

engine_runtime_provider_v1_t MakeProvider(ProviderState &state) {
    engine_runtime_provider_v1_t provider{};
    provider.struct_size = sizeof(provider);
    provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    provider.runtime_id_utf8 = "host-movie-fixture";
    provider.display_name_utf8 = "Native movie host fixture";
    provider.provider_user_data = &state;
    provider.probe = [](void *, const char *) { return 100; };
    provider.create = [](void *data, const engine_runtime_host_v1_t *, const engine_create_desc_t *, void **result) {
        *result = data;
        return ENGINE_RESULT_OK;
    };
    provider.destroy = [](void *) {};
    provider.open_game = [](void *, const char *, const char *) { return ENGINE_RESULT_OK; };
    provider.tick = [](void *, uint32_t) { return ENGINE_RESULT_OK; };
    provider.set_option = [](void *runtime, const engine_option_t *option) {
        if (std::string_view(option->key_utf8) == "wa2.movie.finish") {
            auto &state = *static_cast<ProviderState *>(runtime);
            state.response = option->value_utf8;
            state.waiting = false;
        }
        return ENGINE_RESULT_OK;
    };
    provider.get_plugin_debug_info = [](void *runtime, char *out, uint32_t size, uint32_t *written) {
        const auto &state = *static_cast<ProviderState *>(runtime);
        const auto payload = nlohmann::json{
            {"movieWaiting", state.waiting}, {"pendingMovie", state.movie}, {"pendingMovieId", 42}}.dump();
        const auto length = std::min(payload.size(), static_cast<size_t>(size - 1));
        std::memcpy(out, payload.data(), length);
        out[length] = '\0';
        *written = static_cast<uint32_t>(length);
        return ENGINE_RESULT_OK;
    };
    provider.submit_platform_response = [](void *runtime, const char *operation, const char *argument) {
        static_cast<ProviderState *>(runtime)->response = std::string(operation) + ":" + argument;
        return ENGINE_RESULT_OK;
    };
    return provider;
}

void ExerciseProviderRequests(const std::filesystem::path &scratch) {
    const auto clip = scratch / "provider movie.y4m";
    WriteFixture(clip);
    const auto movie = clip.u8string();
    const auto missing = (scratch / "missing.y4m").u8string();
    ProviderState state;
    const auto provider = MakeProvider(state);
    Check(engine_register_runtime_provider(&provider) == ENGINE_RESULT_OK, "register fixture provider");
    RuntimeSession session;
    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    Check(session.Create(description) == ENGINE_RESULT_OK, "create provider session");
    const engine_option_t runtime{"runtime", "host-movie-fixture"};
    Check(engine_set_option(session.handle(), &runtime) == ENGINE_RESULT_OK &&
        engine_open_game(session.handle(), scratch.u8string().c_str(), nullptr) == ENGINE_RESULT_OK,
        "open provider session");

    auto minori = RuntimeMovies::Create(session.handle(), "minori");
    engine_frame_desc_t frame{};
    Check(minori->Handle({"minori_movie", movie + "\t64\t48\t0\t0\t0"}) &&
        minori->Frame(frame) && frame.width == 4 && frame.height == 4, "start Minori movie request");
    Check(!minori->SkipOnPointerDown(), "respect Minori non-skippable movie");
    minori->Tick(400);
    Check(state.response == "minori_movie:result=complete" && !minori->Frame(frame),
        "finish Minori movie request and release its frame");
    minori->Handle({"minori_movie", movie + "\t64\t48\t0\t0\t1"});
    Check(minori->SkipOnPointerDown() && state.response == "minori_movie:result=skipped", "skip Minori movie");
    minori->Handle({"minori_movie", missing + "\t64\t48\t0\t0\t1"});
    Check(state.response == "minori_movie:result=error&message=media_playback_failed",
        "report failed Minori movie");
    minori.reset();

    for (const char *runtime : {"bgi", "advhd"}) {
        auto movies = RuntimeMovies::Create(session.handle(), runtime);
        Check(movies && movies->Handle({"runtime_movie", movie + "\t64\t48\t0\t0\t1"}) && movies->Frame(frame),
              "start generic movie request");
        Check(movies->Handle({"runtime_movie_stop", ""}) &&
              state.response == "runtime_movie:result=cancel" && !movies->Frame(frame),
              "cancel generic movie and release its frame");
        movies->Handle({"runtime_movie", movie + "\t64\t48\t0\t0\t1"});
        Check(movies->SkipOnPointerDown() && state.response == "runtime_movie:result=skipped",
              "skip a generic runtime movie from pointer input");
        movies->Handle({"runtime_movie", movie + "\t64\t48\t0\t0\t0"});
        movies->SetPaused(true);
        movies->Tick(400);
        Check(movies->Frame(frame) && !movies->SkipOnPointerDown(), "pause and retain a non-skippable movie frame");
        movies->SetPaused(false);
        movies->Tick(400);
        Check(state.response == "runtime_movie:result=complete" && !movies->Frame(frame),
              "finish generic movie on the existing response channel");
        movies->Handle({"runtime_movie", missing + "\t64\t48\t0\t0\t1"});
        Check(state.response == "runtime_movie:result=error&message=media_playback_failed",
              "release generic movie wait on an open error");
    }

    if (auto yuris = RuntimeMovies::Create(session.handle(), "yuris")) {
        Check(yuris->Handle({"yuris.video.play", "INTRO\t" + movie + "\t1\t256\t256\t256\t0\t1"}) &&
              yuris->Frame(frame), "start a named YU-RIS movie");
        yuris->SetPaused(true);
        yuris->Tick(400);
        Check(yuris->Frame(frame), "keep the paused YU-RIS frame");
        yuris->SetPaused(false);
        yuris->Tick(400);
        Check(state.response == "yuris.video:INTRO" && !yuris->Frame(frame),
            "finish the original YU-RIS channel without falling back to MOVIE");
        yuris->Handle({"yuris.video.play", "OPENING\t" + movie + "\t1\t256\t256\t256\t0\t1"});
        Check(yuris->SkipOnPointerDown() && state.response == "yuris.video:OPENING",
            "skip a named YU-RIS movie and deliver its completion");
        yuris->Handle({"yuris.video.play", "MISSING\t" + missing});
        Check(state.response == "yuris.video:MISSING", "release the YU-RIS wait after an open error");
    }

    auto wa2 = RuntimeMovies::Create(session.handle(), "wa2");
    state.movie = movie;
    state.waiting = true;
    state.response.clear();
    wa2->Tick(0);
    Check(wa2->Frame(frame) && state.waiting, "start the movie in a WA2 snapshot");
    state.waiting = false;
    wa2->Tick(40);
    Check(!wa2->Frame(frame) && state.response.empty(), "WA2 provider handles its own skip");
    state.waiting = true;
    wa2->Tick(400);
    Check(state.response == "seen" && !state.waiting, "mark a completed WA2 movie seen");
    wa2->Tick(0);
    state.movie = missing;
    state.waiting = true;
    wa2->Tick(0);
    Check(state.response == "not_seen" && !state.waiting, "release WA2 movie wait after an open error");
}

} // namespace

int main() {
    try {
        const auto scratch = std::filesystem::temp_directory_path() /
            ("aether-movie-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        Check(std::filesystem::create_directory(scratch), "create disposable media directory");
        struct Cleanup {
            std::filesystem::path path;
            ~Cleanup() {
                std::error_code error;
                std::filesystem::remove_all(path, error);
            }
        } cleanup{scratch};
        ExerciseProviderRequests(scratch);
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
