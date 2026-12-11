#pragma once

#include <CoreVideo/CoreVideo.h>

#include "engine_api.h"

namespace aether::native_host {

// Used by the standalone macOS host on the KiriKiri game thread.
bool BeginKirikiriMetalPresentation(engine_handle_t engine);
void EndKirikiriMetalPresentation();
uint64_t KirikiriMetalFrameTexture(engine_handle_t engine, const engine_frame_desc_t &frame);
bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination);
bool ReadKirikiriMetalFrame(uint64_t texture, void *pixels, size_t size, uint32_t stride);

} // namespace aether::native_host
