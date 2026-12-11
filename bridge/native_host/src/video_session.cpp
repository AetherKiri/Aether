#include "aether/native_host/video_session.h"

#include "aether/native_host/movie_player.h"
#include "video_subtitles.h"

#include <new>

using aether::native_host::MoviePlayer;

struct aether_video_session {
    MoviePlayer movie;
    aether::native_host::VideoSubtitles subtitles;
    bool unexpected_error = false;
};

extern "C" aether_video_session *aether_video_session_create(void)
{
    return new (std::nothrow) aether_video_session;
}

extern "C" void aether_video_session_destroy(aether_video_session *session)
{
    delete session;
}

extern "C" bool aether_video_session_open(aether_video_session *session, const char *path)
{
    if (!session) return false;
    try {
        session->unexpected_error = false;
        session->subtitles.Close();
        if (!session->movie.Open(path)) return false;
        try {
            session->movie.LoadSubtitleTracks(session->subtitles, path);
        } catch (...) {
            session->subtitles.Close();
        }
        return true;
    } catch (...) {
        session->unexpected_error = true;
        return false;
    }
}

extern "C" void aether_video_session_tick(aether_video_session *session, uint32_t elapsed_ms)
{
    if (!session || session->unexpected_error) return;
    try {
        session->movie.Tick(elapsed_ms);
    } catch (...) {
        session->unexpected_error = true;
    }
}

extern "C" void aether_video_session_set_paused(aether_video_session *session, bool paused)
{
    if (session && !session->unexpected_error) session->movie.SetPaused(paused);
}

extern "C" bool aether_video_session_seek(aether_video_session *session, int64_t position_ms)
{
    if (!session || session->unexpected_error) return false;
    try {
        return session->movie.Seek(position_ms);
    } catch (...) {
        session->unexpected_error = true;
        return false;
    }
}

extern "C" bool aether_video_session_set_rate(aether_video_session *session, double rate)
{
    if (!session || session->unexpected_error) return false;
    try {
        return session->movie.SetRate(rate);
    } catch (...) {
        return false;
    }
}

extern "C" double aether_video_session_rate(const aether_video_session *session)
{
    return session && !session->unexpected_error ? session->movie.Rate() : 0.0;
}

extern "C" aether_video_state aether_video_session_state(const aether_video_session *session)
{
    if (!session) return {};
    const auto &movie = session->movie;
    if (session->unexpected_error) return {AETHER_VIDEO_FAILED, movie.PositionMs(), movie.DurationMs(), false};

    aether_video_status status = AETHER_VIDEO_IDLE;
    switch (movie.status()) {
    case MoviePlayer::State::Idle:
        break;
    case MoviePlayer::State::Playing:
        status = movie.Paused() ? AETHER_VIDEO_PAUSED : AETHER_VIDEO_PLAYING;
        break;
    case MoviePlayer::State::Ended:
        status = AETHER_VIDEO_ENDED;
        break;
    case MoviePlayer::State::Error:
        status = AETHER_VIDEO_FAILED;
        break;
    }
    return {status, movie.PositionMs(), movie.DurationMs(), movie.Seekable()};
}

extern "C" const uint8_t *aether_video_session_frame(const aether_video_session *session, aether_video_frame *frame)
{
    if (!session || session->unexpected_error || !frame) return nullptr;
    engine_frame_desc_t description{};
    const auto *pixels = session->movie.Frame(description);
    if (pixels) {
        *frame = {description.width, description.height, description.stride_bytes, description.frame_serial};
    }
    return pixels;
}

extern "C" const char *aether_video_session_error(const aether_video_session *session)
{
    if (!session) return nullptr;
    if (session->unexpected_error) return "The native video session failed.";
    const auto error = session->movie.error();
    return error.empty() ? nullptr : error.data();
}

extern "C" const char *aether_video_session_subtitle_tracks(const aether_video_session *session)
{
    return session ? session->subtitles.Tracks() : "[]";
}

extern "C" int32_t aether_video_session_selected_subtitle(const aether_video_session *session)
{
    return session ? session->subtitles.Selected() : 0;
}

extern "C" bool aether_video_session_select_subtitle(aether_video_session *session, int32_t track_id)
{
    if (!session || session->unexpected_error) return false;
    try {
        return session->subtitles.Select(track_id);
    } catch (...) {
        return false;
    }
}

extern "C" const char *aether_video_session_subtitle_text(aether_video_session *session)
{
    if (!session || session->unexpected_error) return "";
    try {
        return session->subtitles.TextAt(session->movie.PositionMs());
    } catch (...) {
        return "";
    }
}
