#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_flash_session aether_flash_session;

typedef enum aether_flash_input_kind {
    AETHER_FLASH_KEY_DOWN = 1,
    AETHER_FLASH_KEY_UP,
    AETHER_FLASH_POINTER_MOVE,
    AETHER_FLASH_POINTER_DOWN,
    AETHER_FLASH_POINTER_UP,
    AETHER_FLASH_WHEEL,
    AETHER_FLASH_TEXT
} aether_flash_input_kind;

typedef struct aether_flash_frame {
    uint32_t width;
    uint32_t height;
    uint32_t stride_bytes;
    uint64_t serial;
} aether_flash_frame;

bool aether_flash_session_renderer_available(void);

// Own each session on one thread, including destruction. The caller holds
// filesystem access for the lifetime of the session. Open renders the first
// frame and accepts an optional legacy bank and device font.
aether_flash_session *aether_flash_session_create(void);
void aether_flash_session_destroy(aether_flash_session *session);
bool aether_flash_session_open(aether_flash_session *session, const char *path,
                               const char *save_bank, const char *legacy_bank, const char *font);
bool aether_flash_session_tick(aether_flash_session *session, double elapsed_ms);
void aether_flash_session_set_paused(aether_flash_session *session, bool paused);

// Positions are in Flash frame pixels. Wheel deltas are in lines in y.
// Key codes use Windows VK codes; pointer codes are 0 left, 1 right, 2 middle.
bool aether_flash_session_input(aether_flash_session *session, aether_flash_input_kind kind,
                                double x, double y, uint32_t code, uint32_t unicode);
// Supply space for frames * 2 interleaved float samples at 44.1 kHz.
bool aether_flash_session_audio(aether_flash_session *session, float *samples, size_t frames);

// The session owns the RGBA8888 frame until the next open, tick or destroy.
const uint8_t *aether_flash_session_frame(const aether_flash_session *session, aether_flash_frame *frame);
const char *aether_flash_session_error(const aether_flash_session *session);

#ifdef __cplusplus
}
#endif
