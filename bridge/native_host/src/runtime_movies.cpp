#include "aether/native_host/runtime_movies.h"

#include "aether/native_host/movie_player.h"
#include "runtime_snapshot.h"

#include <array>

namespace aether::native_host {
namespace {

bool MinoriMovie(std::string_view request, std::string &path, bool &skippable) {
    std::array<std::string_view, 6> fields;
    for (size_t index = 0; index + 1 < fields.size(); ++index) {
        const auto split = request.find('\t');
        if (split == std::string_view::npos) return false;
        fields[index] = request.substr(0, split);
        request.remove_prefix(split + 1);
    }
    if (request != "0" && request != "1") return false;
    path = fields[0];
    skippable = request == "1";
    return !path.empty();
}

} // namespace

struct RuntimeMovies::Playback {
    Playback(engine_handle_t handle, bool wa2_mode) : engine(handle), wa2(wa2_mode) {}

    void Notify(const char *result) {
        movie.Close();
        skippable = false;
        if (wa2) {
            const engine_option_t option{"wa2.movie.finish", result};
            engine_set_option(engine, &option);
        } else {
            engine_submit_platform_response(engine, "minori_movie", result);
        }
    }

    void StartMinori(std::string_view request) {
        std::string path;
        if (!MinoriMovie(request, path, skippable) || !movie.Open(path.c_str())) {
            Notify("result=error&message=media_playback_failed");
        }
    }

    void PollWa2() {
        const auto state = ReadPluginSnapshot(engine, snapshot);
        if (!state.is_object()) return;
        if (!state.value("movieWaiting", false)) {
            if (wa2_waiting) movie.Close();
            wa2_waiting = false;
            wa2_path.clear();
            wa2_id = 0;
            return;
        }
        const auto id = state.value("pendingMovieId", 0);
        auto path = state.value("pendingMovie", std::string{});
        if (wa2_waiting && wa2_path == path && wa2_id == id) return;
        wa2_waiting = true;
        wa2_path = std::move(path);
        wa2_id = id;
        if (!movie.Open(wa2_path.c_str())) Notify("not_seen");
    }

    engine_handle_t engine;
    bool wa2;
    bool paused = false;
    bool skippable = false;
    bool wa2_waiting = false;
    int wa2_id = 0;
    std::string wa2_path;
    std::vector<char> snapshot = std::vector<char>(4096);
    MoviePlayer movie;
};

std::unique_ptr<RuntimeMovies> RuntimeMovies::Create(engine_handle_t engine, std::string_view runtime) {
    if (!engine || (runtime != "minori" && runtime != "wa2")) return {};
    return std::unique_ptr<RuntimeMovies>(new RuntimeMovies(engine, runtime == "wa2"));
}

RuntimeMovies::RuntimeMovies(engine_handle_t engine, bool wa2)
    : playback_(std::make_unique<Playback>(engine, wa2)) {}
RuntimeMovies::~RuntimeMovies() = default;

bool RuntimeMovies::Handle(const PlatformRequest &request) {
    if (playback_->wa2 || request.operation != "minori_movie") return false;
    playback_->StartMinori(request.argument);
    playback_->movie.SetPaused(playback_->paused);
    return true;
}

bool RuntimeMovies::SkipOnPointerDown() {
    if (!playback_->skippable || playback_->movie.status() != MoviePlayer::State::Playing) return false;
    playback_->Notify("result=skipped");
    return true;
}

void RuntimeMovies::Tick(uint32_t elapsed_ms) {
    if (playback_->paused) return;
    if (playback_->wa2) playback_->PollWa2();
    const auto status = playback_->movie.Tick(elapsed_ms);
    if (status == MoviePlayer::State::Ended)
        playback_->Notify(playback_->wa2 ? "seen" : "result=complete");
    else if (status == MoviePlayer::State::Error)
        playback_->Notify(playback_->wa2 ? "not_seen" : "result=error&message=media_playback_failed");
}

void RuntimeMovies::SetPaused(bool paused) {
    playback_->paused = paused;
    playback_->movie.SetPaused(paused);
}

const uint8_t *RuntimeMovies::Frame(engine_frame_desc_t &description) const {
    return playback_->movie.Frame(description);
}

} // namespace aether::native_host
