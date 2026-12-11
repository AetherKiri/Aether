#pragma once

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

// An Apple Flutter bundle can advertise Ren'Py only if the staged SDK,
// adapter and host resources are readable.
bool aether_renpy_flutter_available(void);
// Releases the returned JSON with free().
char *aether_renpy_prepare_launch(const char *game_root, const char *user_root,
                                 const char *managed_library);

#ifdef __cplusplus
}
#endif
