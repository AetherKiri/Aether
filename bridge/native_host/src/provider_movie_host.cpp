#include "provider_movie_host.h"

#include "aether/native_host/movie_player.h"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <memory>

namespace aether::native_host {

using Clock = std::chrono::steady_clock;

struct ProviderMoviePlayback {
    MoviePlayer movie;
    Clock::time_point last_poll = Clock::now();
    bool game_paused = true;

    void UpdatePause(bool host_paused) {
        movie.SetPaused(game_paused || host_paused);
        last_poll = Clock::now();
    }

    engine_media_status_t Poll() {
        const auto now = Clock::now();
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - last_poll).count();
        last_poll = now;
        switch (movie.Tick(static_cast<uint32_t>(std::clamp<int64_t>(elapsed, 0, 100)))) {
            case MoviePlayer::State::Idle: return ENGINE_MEDIA_STATUS_IDLE;
            case MoviePlayer::State::Playing: return movie.Paused() ? ENGINE_MEDIA_STATUS_PAUSED : ENGINE_MEDIA_STATUS_PLAYING;
            case MoviePlayer::State::Ended: return ENGINE_MEDIA_STATUS_ENDED;
            case MoviePlayer::State::Error: return ENGINE_MEDIA_STATUS_ERROR;
        }
        return ENGINE_MEDIA_STATUS_ERROR;
    }
};

namespace {

ProviderMoviePlayback *FromHandle(engine_media_handle_t media) {
    return reinterpret_cast<ProviderMoviePlayback *>(media);
}

} // namespace

ProviderMovieSession::ProviderMovieSession() = default;
ProviderMovieSession::~ProviderMovieSession() = default;

engine_runtime_media_host_v1_t ProviderMovieSession::Host() {
    auto callbacks = *StandaloneProviderMovieHost();
    callbacks.user_data = this;
    return callbacks;
}

void ProviderMovieSession::SetPaused(bool paused) {
    if (paused_ == paused) return;
    paused_ = paused;
    for (const auto &playback : playbacks_) playback->UpdatePause(paused);
}

engine_result_t ProviderMovieSession::Open(void *context, const char *path, engine_media_handle_t *result) {
    if (!result || !path || !*path) return ENGINE_RESULT_INVALID_ARGUMENT;
    *result = nullptr;
    try {
        auto playback = std::make_unique<ProviderMoviePlayback>();
        if (!playback->movie.Open(path)) return ENGINE_RESULT_IO_ERROR;
        auto *session = static_cast<ProviderMovieSession *>(context);
        auto *handle = playback.get();
        playback->UpdatePause(session && session->paused_);
        if (session) session->playbacks_.push_back(std::move(playback));
        else playback.release();
        *result = reinterpret_cast<engine_media_handle_t>(handle);
        return ENGINE_RESULT_OK;
    } catch (...) {
        return ENGINE_RESULT_INTERNAL_ERROR;
    }
}

engine_result_t ProviderMovieSession::Destroy(void *context, engine_media_handle_t media) {
    auto *playback = FromHandle(media);
    if (auto *session = static_cast<ProviderMovieSession *>(context)) {
        auto &playbacks = session->playbacks_;
        const auto entry = std::find_if(playbacks.begin(), playbacks.end(), [playback](const auto &item) {
            return item.get() == playback;
        });
        if (entry != playbacks.end()) playbacks.erase(entry);
    } else {
        delete playback;
    }
    return ENGINE_RESULT_OK;
}

engine_result_t ProviderMovieSession::SetGamePaused(void *context, engine_media_handle_t media, bool paused) {
    if (!media) return ENGINE_RESULT_INVALID_ARGUMENT;
    const auto *session = static_cast<const ProviderMovieSession *>(context);
    auto &playback = *FromHandle(media);
    playback.game_paused = paused;
    playback.UpdatePause(session && session->paused_);
    return ENGINE_RESULT_OK;
}

namespace {

engine_result_t GetState(void *, engine_media_handle_t media, engine_media_state_t *result) {
    if (!media || !result || result->struct_size < sizeof(*result)) return ENGINE_RESULT_INVALID_ARGUMENT;
    auto &playback = *FromHandle(media);
    try {
        engine_media_state_t state{};
        state.struct_size = sizeof(state);
        state.status = playback.Poll();
        state.position_ms = playback.movie.PositionMs();
        state.duration_ms = playback.movie.DurationMs();
        state.playback_rate = 1.0;
        state.seekable = playback.movie.Seekable();
        state.has_audio = playback.movie.HasAudio();
        state.has_video = true;
        engine_frame_desc_t frame{};
        if (playback.movie.Frame(frame)) {
            state.frame_ready = true;
            state.frame_serial = frame.frame_serial;
            state.width = frame.width;
            state.height = frame.height;
        }
        *result = state;
        return ENGINE_RESULT_OK;
    } catch (...) {
        return ENGINE_RESULT_INTERNAL_ERROR;
    }
}

engine_result_t ReadFrame(void *, engine_media_handle_t media, void *pixels, size_t size,
                          engine_frame_desc_t *frame) {
    if (!media || !pixels || !frame || frame->struct_size < sizeof(*frame)) return ENGINE_RESULT_INVALID_ARGUMENT;
    engine_frame_desc_t description{};
    const auto source = FromHandle(media)->movie.Frame(description);
    if (!source) return ENGINE_RESULT_INVALID_STATE;
    const auto length = static_cast<size_t>(description.stride_bytes) * description.height;
    if (length > size) return ENGINE_RESULT_INVALID_ARGUMENT;
    std::memcpy(pixels, source, length);
    *frame = description;
    return ENGINE_RESULT_OK;
}

} // namespace

engine_runtime_media_host_v1_t *StandaloneProviderMovieHost() {
    static auto host = [] {
        engine_runtime_media_host_v1_t callbacks{};
        callbacks.struct_size = sizeof(callbacks);
        callbacks.api_version = ENGINE_RUNTIME_MEDIA_HOST_API_VERSION;
        callbacks.open = ProviderMovieSession::Open;
        callbacks.destroy = ProviderMovieSession::Destroy;
        callbacks.play = [](void *context, engine_media_handle_t media) {
            return ProviderMovieSession::SetGamePaused(context, media, false);
        };
        callbacks.pause = [](void *context, engine_media_handle_t media) {
            return ProviderMovieSession::SetGamePaused(context, media, true);
        };
        callbacks.seek = [](void *, engine_media_handle_t media, int64_t position_ms) {
            if (!media || position_ms < 0) return ENGINE_RESULT_INVALID_ARGUMENT;
            try {
                return FromHandle(media)->movie.Seek(position_ms) ? ENGINE_RESULT_OK : ENGINE_RESULT_NOT_SUPPORTED;
            } catch (...) {
                return ENGINE_RESULT_INTERNAL_ERROR;
            }
        };
        callbacks.set_volume = [](void *, engine_media_handle_t media, double volume) {
            if (!media) return ENGINE_RESULT_INVALID_ARGUMENT;
            return FromHandle(media)->movie.SetVolume(volume) ? ENGINE_RESULT_OK : ENGINE_RESULT_INVALID_ARGUMENT;
        };
        callbacks.get_state = GetState;
        callbacks.read_frame_rgba = ReadFrame;
        return callbacks;
    }();
    return &host;
}

} // namespace aether::native_host
