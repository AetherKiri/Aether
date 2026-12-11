#pragma once

#include <CoreVideo/CoreVideo.h>

#include "runtime_playback.h"

#ifdef __cplusplus
extern "C" {
#endif

// Requests an IOSurface-backed Metal frame. The CPU frame path stays
// available when a texture or buffer cannot be presented.
CVPixelBufferRef aether_runtime_playback_copy_metal_frame(aether_runtime_playback *player,
                                                         const uint64_t *previous_serial,
                                                         engine_frame_desc_t *frame) CF_RETURNS_RETAINED;

#ifdef __cplusplus
}
#endif
