#pragma once

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Returns UTF-8 JSON for an authorized path, or NULL if it cannot be imported.
// The caller releases the returned string with aether_ios_free_import.
__attribute__((visibility("default"))) char *aether_ios_inspect_game(const char *path);
__attribute__((visibility("default"))) char *aether_ios_inspect_library_game(const char *path, const char *previous_runtime);
__attribute__((visibility("default"))) char *aether_ios_inspect_game_with_startup_script(
    const char *path, const char *previous_runtime, const char *qlie_startup_script);
__attribute__((visibility("default"))) char *aether_ios_launch_file_options(const char *path);
__attribute__((visibility("default"))) char *aether_ios_validate_launch_file(
    const char *root, const char *selected_path);
// Prepares the game-local bank before automatic sync can replace the directory.
__attribute__((visibility("default"))) int aether_ios_prepare_qlie_saves(
    const char *game, const char *storage, const char *managed_library);
// PNG buffers are released with aether_ios_free_import.
__attribute__((visibility("default"))) char *aether_ios_cover_preview(const char *root, int small, size_t *length);
__attribute__((visibility("default"))) char *aether_ios_read_cover_image(const char *path, size_t *length);
__attribute__((visibility("default"))) const char *aether_ios_save_cover(const char *root, const void *png, size_t length);
__attribute__((visibility("default"))) const char *aether_ios_save_cover_image(
    const char *root, const void *image, size_t length, const char *source, const char *vndb_id);
__attribute__((visibility("default"))) const char *aether_ios_clear_cover(const char *root);
__attribute__((visibility("default"))) char *aether_ios_game_text(
    const char *root, const char *action, const char *value);
__attribute__((visibility("default"))) char *aether_ios_game_text_for_runtime(
    const char *root, const char *runtime, const char *action, const char *value);
__attribute__((visibility("default"))) char *aether_ios_game_text_in_library(
    const char *root, const char *runtime, const char *action, const char *value, const char *storage);
__attribute__((visibility("default"))) void aether_ios_free_import(char *result);

#ifdef __cplusplus
}
#endif
