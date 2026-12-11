#pragma once

#include <CoreVideo/CoreVideo.h>

#include "frame_output_apple.h"
#include "runtime_playback.h"

#ifdef __cplusplus
extern "C" {
#endif

// Resolve the full block on the game thread after open and before presenting.
// Null preferences inherit from the next source in the launch resolution order.
void aether_runtime_playback_set_frame_enhancement(aether_runtime_playback *player,
                                                  const char *game_json, const char *app_json);
bool aether_runtime_playback_frame_enhancement_requested(const aether_runtime_playback *player);
bool aether_runtime_playback_metal_enhancement_active(const aether_runtime_playback *player);

// Configure the raw-frame renderer from the active session's resolved preferences.
void aether_runtime_playback_configure_apple_frame_output(aether_runtime_playback *player,
                                                         aether_frame_output_apple_renderer *renderer);

// Requests an IOSurface-backed Metal frame. The CPU frame path stays
// available when a texture or buffer cannot be presented.
CVPixelBufferRef aether_runtime_playback_copy_metal_frame(aether_runtime_playback *player,
                                                         const uint64_t *previous_serial,
                                                         engine_frame_desc_t *frame) CF_RETURNS_RETAINED;

typedef enum aether_siglus_metal_frame_status {
    AETHER_SIGLUS_METAL_UNAVAILABLE = 0,
    AETHER_SIGLUS_METAL_WAITING = 1,
    AETHER_SIGLUS_METAL_READY = 2
} aether_siglus_metal_frame_status;

// WAITING means keep the previous output while the producer or buffer pool
// catches up. UNAVAILABLE permits the usual raw-frame fallback.
CVPixelBufferRef aether_runtime_playback_copy_siglus_metal_frame(
    aether_runtime_playback *player, const uint64_t *previous_serial, engine_frame_desc_t *frame,
    aether_frame_output_apple_renderer *renderer, aether_siglus_metal_frame_status *status) CF_RETURNS_RETAINED;

#ifdef __cplusplus
}
#endif
