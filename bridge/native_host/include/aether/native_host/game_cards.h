#pragma once

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { AETHER_GAME_CARDS_MAXIMUM_BYTES = 1024 * 1024 };

// Project a portable Godot export or original catalog into library card hints.
// The result never includes a path, permission or runtime from the old catalog.
// lastPlayed in the result is Unix milliseconds. Null indicates an invalid catalog.
char *aether_game_cards_parse_json(const char *data, size_t size);
char *aether_game_cards_read_json(const char *path);

// Validate a card's relative entry against a freshly authorized game directory.
// For an AIN or a basename from an archive, the directory must identify its runtime.
// The reply is the same {reason, launchFile} object used by manual selection.
char *aether_game_cards_validate_entry_json(const char *root, const char *relative);
void aether_game_cards_free_json(char *json);

#ifdef __cplusplus
}
#endif
