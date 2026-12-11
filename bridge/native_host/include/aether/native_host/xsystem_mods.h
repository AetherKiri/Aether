#ifndef AETHER_NATIVE_HOST_XSYSTEM_MODS_H
#define AETHER_NATIVE_HOST_XSYSTEM_MODS_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// Use the absolute path to the library game's directory. A null or empty
// runtime hint uses the detected runtime. Any hint must match the game.
bool aether_xsystem_mods_available(const char *game_path, const char *runtime_hint);

// On the worker used to serialize launch and game-file operations, call
// "list", "install" with an absolute local file/archive/directory, or
// "uninstall" with an installed MOD ID. Release the result with
// aether_xsystem_mods_free. The result is UTF-8 JSON or NULL on allocation
// failure. Builds without the manager return "unsupported_platform".
char *aether_xsystem_mods_run(const char *game_path, const char *runtime_hint,
                             const char *operation, const char *argument);
void aether_xsystem_mods_free(char *result);

#ifdef __cplusplus
}
#endif

#endif
