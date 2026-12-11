#pragma once

#include "../renpy_native.h"

#ifdef __cplusplus
extern "C" {
#endif

bool aether_renpy_appkit_available(const char *sdk);
void *aether_renpy_appkit_open(uint64_t view, const char *sdk,
                             const char *manifest, const char *bootstrap,
                             const char *greenlet, char **error);

#ifdef __cplusplus
}
#endif
