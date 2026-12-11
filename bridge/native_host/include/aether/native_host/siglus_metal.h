#pragma once

#include "runtime_playback_apple.h"

namespace aether::native_host {

// The texture is borrowed on the owner thread until the next tick or close.
aether_siglus_metal_frame_status GetSiglusMetalFrame(engine_handle_t engine, const uint64_t *previous_serial,
                                                    engine_frame_desc_t *frame, uint64_t *texture);
bool PresentSiglusMetalFrame(uint64_t texture, aether_frame_output_apple_renderer *renderer,
                             CVPixelBufferRef destination, aether_frame_output_plan plan);
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
CVPixelBufferRef CopySiglusMetalFrame(uint64_t texture, aether_frame_output_apple_renderer *renderer,
                                     aether_frame_output_plan plan, aether_siglus_metal_frame_status &status)
    CF_RETURNS_RETAINED;
#endif

} // namespace aether::native_host
