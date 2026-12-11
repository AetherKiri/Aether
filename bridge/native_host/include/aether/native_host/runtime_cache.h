#ifndef AETHER_NATIVE_HOST_RUNTIME_CACHE_H
#define AETHER_NATIVE_HOST_RUNTIME_CACHE_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Hosts pass their own application storage directory. These operations are
// confined to its cache child and must run on an idle playback worker.
// A missing cache is empty. The output of a failed scan is unspecified.
bool aether_runtime_cache_measure(const char *app_storage, int64_t *bytes);
bool aether_runtime_cache_clear(const char *app_storage);

// Pass the same game path and managed-library root used for playback. Passing
// NULL as the managed root uses the absolute game path as its identity.
bool aether_runtime_cache_measure_game(const char *app_storage, const char *game_path,
                                       const char *managed_library, int64_t *bytes);
bool aether_runtime_cache_clear_game(const char *app_storage, const char *game_path,
                                     const char *managed_library);

#ifdef __cplusplus
}
#include <string>

namespace aether::native_host {
std::string PrepareRuntimeGameCache(const char *app_storage, const char *game_path,
                                    const char *managed_library);
}
#endif

#endif
