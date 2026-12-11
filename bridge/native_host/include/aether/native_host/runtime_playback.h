#pragma once

#include <stdbool.h>
#include "engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_runtime_playback aether_runtime_playback;

typedef enum aether_runtime_playback_state {
    AETHER_RUNTIME_IDLE = 0,
    AETHER_RUNTIME_OPENING = 1,
    AETHER_RUNTIME_PLAYING = 2,
    AETHER_RUNTIME_FAILED = 3,
} aether_runtime_playback_state;

// Strings are borrowed from the player until the next open or destruction.
// Available once the most recent open reached the shared launch router.
typedef struct aether_runtime_launch_info {
    const char *runtime;
    const char *host;
    const char *reason;
} aether_runtime_launch_info;

bool aether_runtime_playback_launch_info(const aether_runtime_playback *player,
                                         aether_runtime_launch_info *info);

size_t aether_runtime_playback_provider_count(void);
const char *aether_runtime_playback_provider_at(size_t index);

// The caller serializes calls and holds its file grant for the entire session.
aether_runtime_playback *aether_runtime_playback_create(void);
void aether_runtime_playback_destroy(aether_runtime_playback *player);
void aether_runtime_playback_close(aether_runtime_playback *player);
bool aether_runtime_playback_open(aether_runtime_playback *player, const char *path,
                                 const char *selected_file, const char *app_storage,
                                 const char *default_font);
bool aether_runtime_playback_open_with_library(aether_runtime_playback *player, const char *path,
                                              const char *selected_file, const char *app_storage,
                                              const char *default_font, const char *managed_library);
aether_runtime_playback_state aether_runtime_playback_tick(aether_runtime_playback *player);
bool aether_runtime_playback_set_paused(aether_runtime_playback *player, bool paused);
void aether_runtime_playback_input(aether_runtime_playback *player, const engine_input_event_t *event);

// Returns a borrowed RGBA buffer for a new serial. Pass NULL for the first frame.
// Copy the buffer before the next call to read_frame, open, close or destroy.
const uint8_t *aether_runtime_playback_read_frame(aether_runtime_playback *player,
                                                  const uint64_t *previous_serial,
                                                  engine_frame_desc_t *frame);
const char *aether_runtime_playback_error(const aether_runtime_playback *player);

#ifdef __cplusplus
}
#endif
