#pragma once

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_video_session aether_video_session;

typedef enum aether_video_status {
    AETHER_VIDEO_IDLE,
    AETHER_VIDEO_PLAYING,
    AETHER_VIDEO_PAUSED,
    AETHER_VIDEO_ENDED,
    AETHER_VIDEO_FAILED
} aether_video_status;

typedef struct aether_video_state {
    aether_video_status status;
    int64_t position_ms;
    int64_t duration_ms;
    bool seekable;
} aether_video_state;

typedef struct aether_video_frame {
    uint32_t width;
    uint32_t height;
    uint32_t stride_bytes;
    uint64_t serial;
} aether_video_frame;

// Drive each session from a single serial queue. Open replaces the previous
// clip and starts in the playing state. Tick takes elapsed wall time in ms.
aether_video_session *aether_video_session_create(void);
void aether_video_session_destroy(aether_video_session *session);
bool aether_video_session_open(aether_video_session *session, const char *absolute_path);
void aether_video_session_tick(aether_video_session *session, uint32_t elapsed_ms);
void aether_video_session_set_paused(aether_video_session *session, bool paused);
bool aether_video_session_seek(aether_video_session *session, int64_t position_ms);
// Rate is scoped to the current clip. A zero rate indicates no rate control.
bool aether_video_session_set_rate(aether_video_session *session, double rate);
double aether_video_session_rate(const aether_video_session *session);
aether_video_state aether_video_session_state(const aether_video_session *session);

// The RGBA8888 pixels and error message are borrowed until the next mutation.
const uint8_t *aether_video_session_frame(const aether_video_session *session, aether_video_frame *frame);
const char *aether_video_session_error(const aether_video_session *session);

// The returned strings are borrowed until the next mutation or subtitle text
// query. Track IDs are scoped to the open clip; zero turns subtitles off.
const char *aether_video_session_subtitle_tracks(const aether_video_session *session);
int32_t aether_video_session_selected_subtitle(const aether_video_session *session);
bool aether_video_session_select_subtitle(aether_video_session *session, int32_t track_id);
const char *aether_video_session_subtitle_text(aether_video_session *session);

#ifdef __cplusplus
}
#endif
