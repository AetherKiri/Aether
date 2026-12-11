#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*aether_save_cloud_callback)(void *userdata, const char *status, const char *error);
int32_t aether_save_cloud_begin(int32_t upload, const char *path, const char *game_title,
                                const char *picker_title, void *userdata, aether_save_cloud_callback completion);

#ifdef __cplusplus
}
#endif
