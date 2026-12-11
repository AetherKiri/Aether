#pragma once

#include <CoreVideo/CoreVideo.h>

#include "engine_api.h"
#include "frame_output_apple.h"

namespace aether::native_host {

// Used by the standalone Apple hosts on the KiriKiri game thread.
bool BeginKirikiriMetalPresentation(engine_handle_t engine);
void EndKirikiriMetalPresentation();
void SetKirikiriMetalFrameEnhancement(const GameFrameEnhancementSettings &settings);
bool KirikiriMetalFrameEnhancementActive();
bool ConfigureAppleFrameEnhancement(aether_frame_output_apple_renderer *renderer, bool kirikiri_metal,
                                    const char *config_root, const char *game_json, const char *app_json);
bool ConfigureAppleFrameEnhancement(aether_frame_output_apple_renderer *renderer, bool kirikiri_metal,
                                    bool artemis_metal, const char *config_root, const char *game_json, const char *app_json);
uint64_t KirikiriMetalFrameTexture(engine_handle_t engine, const engine_frame_desc_t &frame);
bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination);
bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination, bool nearest);
bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination, aether_frame_output_plan plan);
bool ReadKirikiriMetalFrame(uint64_t texture, void *pixels, size_t size, uint32_t stride);
#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
CVPixelBufferRef CopyKirikiriMetalFrame(uint64_t texture, uint32_t width, uint32_t height) CF_RETURNS_RETAINED;
CVPixelBufferRef CopyKirikiriMetalFrame(uint64_t texture, uint32_t width, uint32_t height,
                                       bool nearest) CF_RETURNS_RETAINED;
CVPixelBufferRef CopyKirikiriMetalFrame(uint64_t texture, aether_frame_output_plan plan) CF_RETURNS_RETAINED;
#endif

} // namespace aether::native_host
