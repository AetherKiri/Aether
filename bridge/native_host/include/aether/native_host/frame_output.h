#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_frame_output_size {
    uint32_t width;
    uint32_t height;
} aether_frame_output_size;

// Presets fit the source aspect ratio inside the selected bounds, including upscaling.
// NULL, "original" and unknown modes keep the source size. Invalid source sizes return zero.
aether_frame_output_size aether_frame_output_dimensions(aether_frame_output_size source, const char *mode);

typedef struct aether_frame_output_source {
    const uint8_t *pixels;
    size_t byte_count;
    size_t stride_bytes;
    aether_frame_output_size size;
} aether_frame_output_source;

typedef struct aether_frame_output_target {
    uint8_t *pixels;
    size_t byte_count;
    size_t stride_bytes;
    aether_frame_output_size size;
} aether_frame_output_target;

enum aether_frame_output_flags {
    AETHER_FRAME_OUTPUT_NEAREST = 1,
    AETHER_FRAME_OUTPUT_BGRA = 2,
    AETHER_FRAME_OUTPUT_OPAQUE = 4,
    AETHER_FRAME_OUTPUT_BICUBIC = 8,
    AETHER_FRAME_OUTPUT_LANCZOS = 16,
    AETHER_FRAME_OUTPUT_METALFX_SPATIAL = 32,
};

// Native presenters without a spatial scaler use the Godot fallback.
static inline uint32_t aether_frame_output_fallback_sampling(uint32_t sampling) {
    return sampling == AETHER_FRAME_OUTPUT_METALFX_SPATIAL ? (uint32_t)AETHER_FRAME_OUTPUT_BICUBIC : sampling;
}

// Blit source RGBA into a separately owned destination. With no flags this
// uses bilinear sampling and preserves all four channels in RGBA order.
// At most one sampling flag may be supplied. Bicubic, Lanczos and the
// MetalFX fallback produce opaque output, matching Godot presentation.
bool aether_frame_output_blit(const aether_frame_output_source *source,
                             const aether_frame_output_target *target, uint32_t flags);

typedef struct aether_frame_output_plan {
    aether_frame_output_size intermediate;
    aether_frame_output_size output;
    uint32_t sampling;
} aether_frame_output_plan;

// Viewport is the physical draw rectangle, including intentional stretch.
// Bicubic, Lanczos and MetalFX Spatial use it for the final pass, capped
// proportionally at 4096 per axis. Until it is known, use linear at preset size.
// Basic filters use preset size regardless of the viewport.
aether_frame_output_plan aether_frame_output_make_plan(aether_frame_output_size source,
                                                       const char *resolution,
                                                       aether_frame_output_size viewport,
                                                       uint32_t sampling);

typedef struct aether_frame_output_renderer aether_frame_output_renderer;

// Each presenter can reuse an intermediate buffer and filter tables across
// frames. A renderer must be used by only one render call at a time.
aether_frame_output_renderer *aether_frame_output_renderer_create(void);
void aether_frame_output_renderer_destroy(aether_frame_output_renderer *renderer);

// Render into plan.output with optional BGRA and OPAQUE format flags.
// A NULL renderer is allowed when there is no separate intermediate resize.
bool aether_frame_output_render(aether_frame_output_renderer *renderer,
                               const aether_frame_output_source *source,
                               const aether_frame_output_target *target,
                               aether_frame_output_plan plan, uint32_t format_flags);

#ifdef __cplusplus
}
#endif
