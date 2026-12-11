#include "provider_movie_host.h"

#include "aether/native_host/movie_player.h"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <memory>

namespace aether::native_host {
namespace {

using Clock = std::chrono::steady_clock;

struct Playback {
    MoviePlayer movie;
    Clock::time_point last_poll = Clock::now();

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

Playback *FromHandle(engine_media_handle_t media) {
    return reinterpret_cast<Playback *>(media);
}

engine_result_t Open(void *, const char *path, engine_media_handle_t *result) {
    if (!result || !path || !*path) return ENGINE_RESULT_INVALID_ARGUMENT;
    *result = nullptr;
    try {
        auto playback = std::make_unique<Playback>();
        if (!playback->movie.Open(path)) return ENGINE_RESULT_IO_ERROR;
        playback->movie.SetPaused(true);
        *result = reinterpret_cast<engine_media_handle_t>(playback.release());
        return ENGINE_RESULT_OK;
    } catch (...) {
        return ENGINE_RESULT_INTERNAL_ERROR;
    }
}

engine_result_t Destroy(void *, engine_media_handle_t media) {
    delete FromHandle(media);
    return ENGINE_RESULT_OK;
}

engine_result_t SetPaused(engine_media_handle_t media, bool paused) {
    if (!media) return ENGINE_RESULT_INVALID_ARGUMENT;
    auto &playback = *FromHandle(media);
    playback.movie.SetPaused(paused);
    playback.last_poll = Clock::now();
    return ENGINE_RESULT_OK;
}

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
        callbacks.open = Open;
        callbacks.destroy = Destroy;
        callbacks.play = [](void *, engine_media_handle_t media) { return SetPaused(media, false); };
        callbacks.pause = [](void *, engine_media_handle_t media) { return SetPaused(media, true); };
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
