#pragma once

#include <CoreVideo/CoreVideo.h>

#include "frame_output.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_frame_output_apple_renderer aether_frame_output_apple_renderer;

aether_frame_output_apple_renderer *aether_frame_output_apple_renderer_create(void);
void aether_frame_output_apple_renderer_destroy(aether_frame_output_apple_renderer *renderer);
void aether_frame_output_apple_configure_enhancement(aether_frame_output_apple_renderer *renderer,
                                                     const char *game_path);
bool aether_frame_output_apple_has_enhancement(const aether_frame_output_apple_renderer *renderer);
// Reports the last presented frame. A configured graph can fall back at runtime.
bool aether_frame_output_apple_enhancement_active(const aether_frame_output_apple_renderer *renderer);
// Borrowed JSON listing the presets and stages available in the linked build.
const char *aether_frame_output_apple_enhancement_capabilities_json(void);

// Render into a separately owned BGRA pixel buffer, ready to present on return.
bool aether_frame_output_apple_render(aether_frame_output_apple_renderer *renderer,
                                     const aether_frame_output_source *source,
                                     CVPixelBufferRef target, aether_frame_output_plan plan, bool opaque);

#ifdef __cplusplus
}

namespace aether::native_host {
struct GameFrameEnhancementSettings;
void ConfigureAppleFrameEnhancement(aether_frame_output_apple_renderer *renderer,
                                    const GameFrameEnhancementSettings &settings);
}
#endif
