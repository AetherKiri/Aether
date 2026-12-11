#pragma once

#include <stdbool.h>
#include "engine_api.h"
#include "frame_output.h"
#include "runtime_text_input.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_runtime_playback aether_runtime_playback;

typedef enum aether_runtime_playback_state {
    AETHER_RUNTIME_IDLE = 0,
    AETHER_RUNTIME_OPENING = 1,
    AETHER_RUNTIME_PLAYING = 2,
    AETHER_RUNTIME_FAILED = 3,
    AETHER_RUNTIME_FINISHED = 4,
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

// Returns the static portable sampling filter selected when the session opened, or NULL.
const char *aether_runtime_playback_game_scaling(const aether_runtime_playback *player);
// The config directory or entry selected when the session opened. Borrowed until close or reopen.
const char *aether_runtime_playback_game_render_config_root(const aether_runtime_playback *player);

// Resolve the Flutter preferences against the portable game filter once after open.
void aether_runtime_playback_set_output_sampling(aether_runtime_playback *player,
                                                const char *override_mode, const char *default_mode);
uint32_t aether_runtime_playback_output_sampling(const aether_runtime_playback *player);
// Resolve the portable preset and Flutter preferences after open, before reading frames.
void aether_runtime_playback_set_output_resolution(aether_runtime_playback *player,
                                                   const char *override_mode, const char *default_mode);
// The Flutter draw rectangle in physical pixels, or zero before layout.
void aether_runtime_playback_set_output_viewport(aether_runtime_playback *player, aether_frame_output_size viewport);
// The presentation plan never changes the source frame descriptor or engine coordinates.
aether_frame_output_plan aether_runtime_playback_output_plan(const aether_runtime_playback *player,
                                                            aether_frame_output_size source);
aether_frame_output_size aether_runtime_playback_output_size(const aether_runtime_playback *player,
                                                           aether_frame_output_size source);

size_t aether_runtime_playback_provider_count(void);
const char *aether_runtime_playback_provider_at(size_t index);

// The caller serializes calls and holds its file grant for the entire session.
aether_runtime_playback *aether_runtime_playback_create(void);
void aether_runtime_playback_destroy(aether_runtime_playback *player);
void aether_runtime_playback_close(aether_runtime_playback *player);
// Select the next open's KiriKiri plugin preference ("krkrsdl3" or "aether_all").
// NULL or an unknown value selects Core. An explicit close clears the pending preference.
void aether_runtime_playback_set_kirikiri_plugin_load_mode(aether_runtime_playback *player, const char *mode);
bool aether_runtime_playback_open(aether_runtime_playback *player, const char *path,
                                 const char *selected_file, const char *app_storage,
                                 const char *default_font);
bool aether_runtime_playback_open_with_library(aether_runtime_playback *player, const char *path,
                                              const char *selected_file, const char *app_storage,
                                              const char *default_font, const char *managed_library);
// For a persisted library entry, previous_runtime preserves a known provider
// when a reduced build can only detect the ambiguous KiriKiri fallback.
bool aether_runtime_playback_open_library_game(aether_runtime_playback *player, const char *path,
                                             const char *selected_file, const char *app_storage,
                                             const char *default_font, const char *managed_library,
                                             const char *previous_runtime);
// iOS cards retain the original absolute path for managed save migration.
bool aether_runtime_playback_open_ios_game(aether_runtime_playback *player, const char *path,
                                           const char *selected_file, const char *app_storage,
                                           const char *default_font, const char *managed_library,
                                           const char *previous_runtime, const char *prior_game_root);
// Opens a library game with an optional QLIE archive-relative startup script.
bool aether_runtime_playback_open_game_with_startup_script(
    aether_runtime_playback *player, const char *path, const char *selected_file,
    const char *app_storage, const char *default_font, const char *managed_library,
    const char *previous_runtime, const char *prior_game_root, const char *qlie_startup_script);
aether_runtime_playback_state aether_runtime_playback_tick(aether_runtime_playback *player);
// Query after tick first returns PLAYING. The library route can still be labelled KiriKiri.
bool aether_runtime_playback_uses_artemis(const aether_runtime_playback *player);
bool aether_runtime_playback_set_paused(aether_runtime_playback *player, bool paused);
void aether_runtime_playback_input(aether_runtime_playback *player, const engine_input_event_t *event);
bool aether_runtime_playback_get_text_input(aether_runtime_playback *player, aether_runtime_text_input_state *state);
bool aether_runtime_playback_edit_text(aether_runtime_playback *player, const aether_runtime_text_edit *edit);

// Live System 4/3.5 modifier control on the playback owner thread. An accepted
// open/read can leave state_json NULL during startup. Otherwise the snapshot is
// borrowed until the next modifier call or playback close.
bool aether_runtime_playback_xsystem_modifier(aether_runtime_playback *player, const char *operation,
                                             const char *payload, const char *profile, const char **state_json);

// Strings are borrowed until the next poll, close, open or destroy.
typedef struct aether_runtime_platform_request {
    const char *operation;
    const char *argument;
} aether_runtime_platform_request;

bool aether_runtime_playback_poll_platform_request(aether_runtime_playback *player,
                                                   aether_runtime_platform_request *request);
bool aether_runtime_playback_submit_platform_response(aether_runtime_playback *player,
                                                      const char *operation, const char *argument);

// Returns a borrowed RGBA buffer for a new serial. Pass NULL for the first frame.
// Copy the buffer before the next call to read_frame, open, close or destroy.
const uint8_t *aether_runtime_playback_read_frame(aether_runtime_playback *player,
                                                  const uint64_t *previous_serial,
                                                  engine_frame_desc_t *frame);
const char *aether_runtime_playback_error(const aether_runtime_playback *player);

#ifdef __cplusplus
}
#endif
