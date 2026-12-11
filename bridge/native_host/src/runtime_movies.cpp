#include "aether/native_host/runtime_movies.h"

#include "aether/native_host/movie_player.h"
#include "runtime_snapshot.h"

#include <array>
#include <charconv>
#include <cmath>
#include <cstdint>
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
#include "yuris_ymv.h"

#include <algorithm>
#include <cctype>
#include <filesystem>
#endif

namespace aether::native_host {
namespace {

bool ParseMovieNumber(std::string_view field, uint64_t &number) {
    if (field.empty()) return false;
    const auto result = std::from_chars(field.data(), field.data() + field.size(), number);
    return result.ec == std::errc{} && result.ptr == field.data() + field.size();
}

struct MovieRequest {
    std::string path;
    std::string token;
    bool skippable = false;
    double volume = 1;
    int64_t start_ms = 0;
};

bool DecodeNexasMovieRequest(std::string_view request, MovieRequest &decoded) {
    std::array<std::string_view, 4> fields;
    size_t count = 0;
    while (count < fields.size()) {
        const auto split = request.find('\t');
        fields[count++] = request.substr(0, split);
        if (split == std::string_view::npos) break;
        if (count == fields.size()) return false;
        request.remove_prefix(split + 1);
    }
    if (count < 3 || fields[0].empty() || (fields[2] != "0" && fields[2] != "1")) return false;
    int64_t level = 0;
    const auto parsed = std::from_chars(fields[1].data(), fields[1].data() + fields[1].size(), level);
    if (parsed.ec != std::errc{} || parsed.ptr != fields[1].data() + fields[1].size()) return false;
    if (count == 4) {
        uint64_t start = 0;
        if (level < -10000 || level > 0 || !ParseMovieNumber(fields[3], start) || start > INT32_MAX)
            return false;
        decoded.volume = level == -10000 ? 0 : std::pow(10.0, level / 2000.0);
        decoded.start_ms = static_cast<int64_t>(start);
    } else {
        if (level < 0 || level > 100) return false;
        decoded.volume = level / 100.0;
    }
    decoded.path = fields[0];
    decoded.skippable = fields[2] == "1";
    return true;
}

bool DecodeMovieRequest(std::string_view request, bool systemc, MovieRequest &decoded) {
    std::array<std::string_view, 8> fields;
    const size_t count = systemc ? 8 : 6;
    for (size_t index = 0; index + 1 < count; ++index) {
        const auto split = request.find('\t');
        if (split == std::string_view::npos) return false;
        fields[index] = request.substr(0, split);
        request.remove_prefix(split + 1);
    }
    fields[count - 1] = request;
    if (fields[0].empty() || (fields[5] != "0" && fields[5] != "1")) return false;
    if (systemc) {
        uint64_t token = 0, gain = 0;
        if (!ParseMovieNumber(fields[6], token) || !ParseMovieNumber(fields[7], gain) || gain > 100) return false;
        decoded.token = fields[6];
        decoded.volume = gain / 100.0;
    }
    decoded.path = fields[0];
    decoded.skippable = fields[5] == "1";
    return true;
}

} // namespace

struct RuntimeMovies::Playback {
    Playback(engine_handle_t handle, std::string_view runtime)
        : engine(handle), wa2(runtime == "wa2"), generic_requests(runtime == "bgi" || runtime == "advhd" || runtime == "nexas"),
          yuris(runtime == "yuris"), systemc(runtime == "systemc"), nexas(runtime == "nexas") {}

    const char *Operation() const {
        if (yuris) return "yuris.video";
        return generic_requests || systemc ? "runtime_movie" : "minori_movie";
    }

    bool IsPaused() const { return paused || provider_paused; }

    void Notify(const char *result) {
        movie.Close();
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
        ymv.reset();
        ymv_pixels.clear();
#endif
        skippable = false;
        if (wa2) {
            const engine_option_t option{"wa2.movie.finish", result};
            engine_set_option(engine, &option);
        } else {
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
            if (yuris) {
                engine_submit_platform_response(engine, Operation(), video_channel.c_str());
                return;
            }
#endif
            const auto response = movie_token.empty() ? std::string(result)
                : std::string(result) + "&token=" + movie_token;
            movie_token.clear();
            engine_submit_platform_response(engine, Operation(), response.c_str());
        }
    }

    void Start(std::string_view request) {
        MovieRequest decoded;
        movie_token.clear();
        provider_paused = false;
        if (!(nexas ? DecodeNexasMovieRequest(request, decoded) : DecodeMovieRequest(request, systemc, decoded))) {
            Notify("result=error&message=media_playback_failed");
            return;
        }
        movie_token = std::move(decoded.token);
        skippable = decoded.skippable;
        if (!movie.Open(decoded.path.c_str()) ||
            (nexas && (!movie.SetVolume(decoded.volume) ||
                       (decoded.start_ms > 0 && !movie.Seek(decoded.start_ms))))) {
            Notify("result=error&message=media_playback_failed");
        } else if (systemc) {
            movie.SetVolume(decoded.volume);
        }
    }

#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    void StartYuris(std::string_view request) {
        std::array<std::string_view, 8> fields{};
        for (auto &field : fields) {
            const auto separator = request.find('\t');
            field = request.substr(0, separator);
            if (separator == std::string_view::npos) break;
            request.remove_prefix(separator + 1);
        }
        movie.Close();
        ymv.reset();
        ymv_pixels.clear();
        const std::string path(fields[1]);
        auto extension = std::filesystem::u8path(path).extension().u8string();
        std::transform(extension.begin(), extension.end(), extension.begin(),
            [](unsigned char c) { return std::tolower(c); });
        skippable = fields[7] == "1";
        video_channel = fields[0];
        if (extension == ".ymv") {
            auto decoder = std::make_unique<aetherkiri::yuris::YurisYmvDecoder>();
            if (decoder->Open(std::filesystem::u8path(path)) && decoder->DecodeFrame(0, &ymv_pixels)) {
                ymv = std::move(decoder);
                ymv_position = 0;
                ymv_frame = 0;
                ++ymv_serial;
                return;
            }
        } else if (!path.empty() && movie.Open(path.c_str())) {
            movie.SetPaused(paused);
            return;
        }
        Notify("result=error&message=video_playback_failed");
    }

    void TickYmv(uint32_t elapsed_ms) {
        const auto &info = ymv->info();
        ymv_position += elapsed_ms;
        if (ymv_position >= info.duration_ms) {
            Notify("result=complete");
            return;
        }
        const auto index = std::min<uint64_t>(info.frames - 1, ymv_position * info.fps / 1000);
        if (index != ymv_frame) {
            if (!ymv->DecodeFrame(static_cast<uint32_t>(index), &ymv_pixels)) {
                Notify("result=error&message=ymv_decode_failed");
                return;
            }
            ymv_frame = index;
            ++ymv_serial;
        }
    }
#endif

    bool Active() const {
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
        if (ymv) return true;
#endif
        return movie.status() == MoviePlayer::State::Playing;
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
    bool generic_requests;
    bool yuris;
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    std::unique_ptr<aetherkiri::yuris::YurisYmvDecoder> ymv;
    std::vector<uint8_t> ymv_pixels;
    std::string video_channel;
    uint64_t ymv_position = 0;
    uint64_t ymv_frame = 0;
    uint64_t ymv_serial = 0;
#endif
    bool systemc;
    bool nexas;
    bool paused = false;
    bool provider_paused = false;
    bool skippable = false;
    std::string movie_token;
    bool wa2_waiting = false;
    int wa2_id = 0;
    std::string wa2_path;
    std::vector<char> snapshot = std::vector<char>(4096);
    MoviePlayer movie;
};

std::unique_ptr<RuntimeMovies> RuntimeMovies::Create(engine_handle_t engine, std::string_view runtime) {
    bool supported = runtime == "minori" || runtime == "wa2" || runtime == "bgi" ||
        runtime == "systemc" || runtime == "advhd" || runtime == "nexas";
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    supported = supported || runtime == "yuris";
#endif
    if (!engine || !supported) return {};
    return std::unique_ptr<RuntimeMovies>(new RuntimeMovies(engine, runtime));
}

RuntimeMovies::RuntimeMovies(engine_handle_t engine, std::string_view runtime)
    : playback_(std::make_unique<Playback>(engine, runtime)) {}
RuntimeMovies::~RuntimeMovies() = default;

bool RuntimeMovies::Handle(const PlatformRequest &request) {
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (playback_->yuris) {
        if (request.operation == "yuris.video.play") {
            playback_->StartYuris(request.argument);
            return true;
        }
        if (request.operation == "yuris.video.stop") {
            if (playback_->Active()) playback_->Notify("result=stopped");
            return true;
        }
        return false;
    }
#endif
    if ((playback_->generic_requests || playback_->systemc) && request.operation == "runtime_movie_stop") {
        if (playback_->movie.status() != MoviePlayer::State::Idle) playback_->Notify("result=cancel");
        return true;
    }
    if (playback_->systemc && request.operation == "runtime_movie_gain") {
        uint64_t gain = 0;
        if (ParseMovieNumber(request.argument, gain) && gain <= 100) {
            playback_->movie.SetVolume(gain / 100.0);
        }
        return true;
    }
    if (playback_->systemc && request.operation == "runtime_movie_pause") {
        if (request.argument == "0" || request.argument == "1") {
            playback_->provider_paused = request.argument == "1";
            playback_->movie.SetPaused(playback_->IsPaused());
        }
        return true;
    }
    if (playback_->wa2 || request.operation != playback_->Operation()) return false;
    playback_->Start(request.argument);
    playback_->movie.SetPaused(playback_->IsPaused());
    return true;
}

bool RuntimeMovies::SkipOnPointerDown() {
    if (!playback_->skippable || !playback_->Active()) return false;
    playback_->Notify("result=skipped");
    return true;
}

void RuntimeMovies::Tick(uint32_t elapsed_ms) {
    if (playback_->IsPaused()) return;
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (playback_->ymv) {
        playback_->TickYmv(elapsed_ms);
        return;
    }
#endif
    if (playback_->wa2) playback_->PollWa2();
    const auto status = playback_->movie.Tick(elapsed_ms);
    if (status == MoviePlayer::State::Ended)
        playback_->Notify(playback_->wa2 ? "seen" : "result=complete");
    else if (status == MoviePlayer::State::Error)
        playback_->Notify(playback_->wa2 ? "not_seen" : "result=error&message=media_playback_failed");
}

void RuntimeMovies::SetPaused(bool paused) {
    playback_->paused = paused;
    playback_->movie.SetPaused(playback_->IsPaused());
}

const uint8_t *RuntimeMovies::Frame(engine_frame_desc_t &description) const {
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (playback_->ymv && !playback_->ymv_pixels.empty()) {
        const auto &info = playback_->ymv->info();
        description = {};
        description.struct_size = sizeof(description);
        description.width = info.width;
        description.height = info.height;
        description.stride_bytes = info.width * 4;
        description.pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
        description.frame_serial = (uint64_t{1} << 63) | playback_->ymv_serial;
        return playback_->ymv_pixels.data();
    }
#endif
    return playback_->movie.Frame(description);
}

} // namespace aether::native_host
