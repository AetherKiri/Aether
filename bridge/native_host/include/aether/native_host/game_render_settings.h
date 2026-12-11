#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_game_render_settings {
    const char *scaling;
    const char *output_resolution;
} aether_game_render_settings;

// Read both fields in one pass. Each field is a static canonical string or NULL.
aether_game_render_settings aether_game_render_read_settings(const char *path);

// Optional scaling, outputResolution and frameEnhancement fields from the game file.
// Release the resulting UTF-8 JSON using aether_game_render_free_json.
char *aether_game_render_read_settings_json(const char *path);
void aether_game_render_free_json(char *json);

// Read the game's portable presentation filter from its directory or file entry.
// Returns a static canonical filter name, or NULL to use the app setting.
const char *aether_game_render_scaling(const char *path);

// Resolve a supported Flutter override, portable filter or app default, in order.
// Returns one AETHER_FRAME_OUTPUT_* sampling flag or zero for bilinear.
uint32_t aether_game_render_sampling_flags(const char *override_mode, const char *file_mode,
                                           const char *default_mode);

// Resolve supported override, file and default presets in order. Always returns a
// static canonical name, with "original" used when none of the choices apply.
const char *aether_game_render_resolve_output_resolution(const char *override_mode, const char *file_mode,
                                                         const char *default_mode);

#ifdef __cplusplus
}
#endif
