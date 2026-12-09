#ifndef AETHERKIRI_SIGLUS_FFI_H_
#define AETHERKIRI_SIGLUS_FFI_H_

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

/*
 * C ABI contract between bridge/siglus_runtime (C++) and the siglus_rs
 * "aether host" in packages/AetherSiglus.
 *
 * The Rust side renders offscreen via wgpu and supports shared textures or
 * CPU readback. Input arrives through explicit calls. Error codes mirror
 * engine_result_t from engine_api.h so they can be passed through directly.
 */

#define SIGLUS_AK_FFI_API_VERSION 0x00010000u

/* Result codes (mirror engine_result_t). */
#define SIGLUS_AK_OK 0
#define SIGLUS_AK_EXIT_REQUESTED 1
#define SIGLUS_AK_INVALID_ARGUMENT (-1)
#define SIGLUS_AK_INVALID_STATE (-2)
#define SIGLUS_AK_NOT_SUPPORTED (-3)
#define SIGLUS_AK_IO_ERROR (-4)
#define SIGLUS_AK_INTERNAL_ERROR (-5)

/* Mouse button codes accepted by siglus_ak_mouse_button. */
#define SIGLUS_AK_BUTTON_LEFT 0
#define SIGLUS_AK_BUTTON_RIGHT 1
#define SIGLUS_AK_BUTTON_MIDDLE 2

#ifdef __cplusplus
extern "C" {
#endif

/* Borrowed Metal device and retained BGRA8 host target pool (optional). */
void *siglus_ak_metal_device(void *handle);
int32_t siglus_ak_select_metal_target(void *handle, void *texture, uint32_t width, uint32_t height);
/* Non-blocking producer completion status for a shared native target. */
int32_t siglus_ak_metal_target_ready(void *handle, void *texture);
void siglus_ak_clear_metal_targets(void *handle);

/* ABI handshake; call once and compare against SIGLUS_AK_FFI_API_VERSION. */
uint32_t siglus_ak_ffi_api_version(void);

/* Optional process-lifetime, thread-safe JPEG decoder. Zero means success;
 * errors fall back to Rust. The decoder validates width/height against the JPEG
 * header before writing exactly width*height*4 top-down RGBA8 bytes. Borrowed
 * buffers must not escape the call; exceptions must not cross the ABI. */
typedef int32_t (*siglus_jpeg_decode_fn)(const uint8_t *, size_t, uint32_t,
                                        uint32_t, uint8_t *, size_t);
int32_t siglus_register_jpeg_decoder(siglus_jpeg_decode_fn decoder);

/* Creates an empty host shell (no GPU work yet). Owned; destroy exactly once
 * with siglus_ak_destroy. scale_factor > 0 selects the logical pixel density;
 * non-finite or non-positive values fall back to 1.0. */
void *siglus_ak_create(float scale_factor);
int32_t siglus_ak_set_cache_path(void *handle, const char *path);

/* Optional synchronous log sink. Register before open to receive startup
 * messages. The callback and user_data must remain valid until replaced or
 * until handle destruction. Message text is borrowed for the call. The callback
 * must not reenter the handle or unwind across the FFI boundary. */
typedef void (*siglus_ak_log_fn)(void *user_data, const char *message_utf8);
void siglus_ak_set_log_callback(void *handle, siglus_ak_log_fn callback, void *user_data);

/* Builds the offscreen renderer and boots the scene VM synchronously.
 * Returns SIGLUS_AK_OK, or a negative code with details from
 * siglus_ak_last_error. Only one game can be open per shell. */
int32_t siglus_ak_open(void *handle, const char *game_root_utf8,
                       uint32_t width, uint32_t height);

/* Tears down the open game but keeps the shell usable for another open. */
void siglus_ak_close(void *handle);

/* Destroys the shell; the handle is invalid afterwards. */
void siglus_ak_destroy(void *handle);

typedef int64_t (*siglus_image_read_fn)(void *, const char *, uint8_t *, size_t);
int32_t siglus_ak_set_image_reader(void *handle, void *context, siglus_image_read_fn read);

typedef struct siglus_media_state_t {
    uint32_t width, height, frame_ready, ended;
    uint64_t position_ms, serial;
} siglus_media_state_t;

typedef struct siglus_media_backend_t {
    void *context;
    void *(*open)(void *, const char *, double);
    void (*close)(void *, void *);
    void (*pause)(void *, void *, bool);
    void (*volume)(void *, void *, double);
    bool (*state)(void *, void *, siglus_media_state_t *);
    bool (*read)(void *, void *, uint8_t *, size_t, uint32_t, uint32_t);
} siglus_media_backend_t;

int32_t siglus_ak_set_media_backend(void *handle, const siglus_media_backend_t *backend);

int32_t siglus_ak_resize(void *handle, uint32_t width, uint32_t height);

/* Returns the game-native Gameexe SCREEN_SIZE. Embedded presentation hosts
 * keep the offscreen renderer at this size and upscale the resulting frame. */
int32_t siglus_ak_game_screen_size(void *handle, uint32_t *out_width,
                                   uint32_t *out_height);

/* Advances simulation + renders one offscreen frame. Returns SIGLUS_AK_OK,
 * SIGLUS_AK_EXIT_REQUESTED when the engine asked to quit, or negative. */
int32_t siglus_ak_step(void *handle, uint32_t dt_ms);
int32_t siglus_ak_set_paused(void *handle, int32_t paused);
int32_t siglus_ak_cache_stats(void *handle, uint64_t *cpu_bytes, uint64_t *gpu_bytes,
                            uint64_t *cpu_limit, uint64_t *gpu_limit);
int32_t siglus_ak_debug_info(void *handle, char *output, size_t size);

/* Frame geometry of the latest rendered frame (tightly packed RGBA rows).
 * Out pointers may be null individually. */
int32_t siglus_ak_get_frame_desc(void *handle, uint32_t *out_width,
                                 uint32_t *out_height,
                                 uint32_t *out_stride_bytes);

/* Blocks until the staged frame lands in CPU memory and copies exactly
 * width * height * 4 bytes into out_pixels. Call after every successful
 * siglus_ak_step. */
int32_t siglus_ak_read_frame_rgba(void *handle, uint8_t *out_pixels,
                                  size_t out_size);

int32_t siglus_ak_mouse_move(void *handle, double x, double y);
int32_t siglus_ak_pointer_cancel(void *handle);
int32_t siglus_ak_mouse_button(void *handle, int32_t button, int32_t pressed);
/* phase: 0 = begin, 1 = move, 2 = end (upstream mobile-host convention). */
int32_t siglus_ak_touch(void *handle, int32_t phase, double x, double y);
int32_t siglus_ak_mouse_wheel(void *handle, int32_t delta_y);
/* Platform/VK-style key codes (0x1B escape, ASCII letters/digits, ...). */
int32_t siglus_ak_key(void *handle, int32_t key_code, int32_t pressed);
/* NUL-terminated UTF-8; null clears the IME composition. */
int32_t siglus_ak_text_input(void *handle, const char *text_utf8);

typedef struct siglus_ak_text_input_state_t {
    uint32_t active;
    int32_t x, y;
    uint32_t text_bytes;
    int32_t selection_start, selection_end;
} siglus_ak_text_input_state_t;
int32_t siglus_ak_get_text_input_state(void *handle, siglus_ak_text_input_state_t *output);
int32_t siglus_ak_copy_text_input_text(void *handle, char *output, size_t size, uint32_t *written);
int32_t siglus_ak_ime_preedit(void *handle, const char *text_utf8, int32_t start, int32_t length);

/* Native message box bridge; pass null callback for engine-internal UI.
 * String pointers are valid only for the duration of the callback; answers
 * are delivered later via siglus_ak_submit_messagebox_result. */
typedef void (*siglus_ak_messagebox_fn)(void *user_data, uint64_t request_id,
                                        int32_t kind, const char *title_utf8,
                                        const char *message_utf8);
int32_t siglus_ak_set_messagebox_callback(void *handle,
                                          siglus_ak_messagebox_fn callback,
                                          void *user_data);

typedef void (*siglus_ak_platform_request_fn)(void *user_data, const char *operation,
                                             const char *argument);
int32_t siglus_ak_set_platform_request_callback(void *handle,
                                               siglus_ak_platform_request_fn callback,
                                               void *user_data);
int32_t siglus_ak_submit_platform_response(void *handle, const char *operation,
                                          const char *argument);
int32_t siglus_ak_joypad_button(void *handle, uint32_t button, uint32_t pressed);
int32_t siglus_ak_submit_messagebox_result(void *handle, uint64_t request_id,
                                           int64_t value);

/* Last error for this shell; valid until the next FFI call on it. */
const char *siglus_ak_last_error(void *handle);

/*
 * Audio PCM bridge.
 *
 * The Rust mixer runs on a private kira backend (see
 * overlay/files/aether_audio_bridge.rs) and pushes interleaved stereo f32
 * samples into an in-process FIFO instead of owning an audio device. The C++
 * provider drains the FIFO through the calls below and feeds an OpenAL
 * streaming output (the same cross-platform audio path the embedded Artemis
 * runtime uses). All functions are process-global (independent of any shell
 * handle) and additive to 0x00010000 of this header.
 */

/* Negotiated stream format; constant for the process lifetime. Returns
 * SIGLUS_AK_OK, or SIGLUS_AK_INVALID_ARGUMENT when both out pointers are
 * null. */
int32_t siglus_ak_audio_get_format(uint32_t *out_sample_rate,
                                   uint32_t *out_channels);

/* Drains up to out_capacity_samples interleaved stereo f32 samples into
 * out_samples. Returns the number of samples written (0..capacity), or a
 * negative SIGLUS_AK_* code (SIGLUS_AK_INVALID_STATE until a game opened its
 * mixer). Safe to call from an audio callback thread: never blocks. */
int64_t siglus_ak_read_audio_f32(float *out_samples,
                                 size_t out_capacity_samples);

/* Cumulative mixer-side counters, useful to detect stalls: written frames
 * advancing while read samples stall means the consumer is not keeping up. */
int32_t siglus_ak_audio_stats(uint64_t *out_written_frames,
                              uint64_t *out_dropped_samples);

#ifdef __cplusplus
}  /* extern "C" */
#endif

#endif  /* AETHERKIRI_SIGLUS_FFI_H_ */
