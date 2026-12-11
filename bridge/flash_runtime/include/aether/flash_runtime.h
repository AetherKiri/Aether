#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_flash aether_flash;

aether_flash *aether_flash_open(const char *path, const char *storage, const char *legacy_storage);
void aether_flash_close(aether_flash *flash);
const char *aether_flash_error(void);
bool aether_flash_renderer_available(void);
uint32_t aether_flash_width(const aether_flash *flash);
uint32_t aether_flash_height(const aether_flash *flash);
bool aether_flash_tick(aether_flash *flash, double elapsed_ms, uint8_t *pixels, size_t capacity);
bool aether_flash_audio(const aether_flash *flash, float *samples, size_t frames);
bool aether_flash_font(aether_flash *flash, const char *path);
void aether_flash_pause(aether_flash *flash, bool paused);
bool aether_flash_input(aether_flash *flash, uint32_t kind, double x, double y, uint32_t code, uint32_t unicode);

#ifdef __cplusplus
}
#endif
