#include "media.h"
#include <cstddef>

namespace {
    struct MediaState {
        uint32_t status;
        uint32_t width;
        uint32_t height;
        uint32_t ready;
        int64_t position_ms;
        uint64_t serial;
    };
    using Host = engine_runtime_media_host_v1_t;
    struct MediaApi {
        Host *host;
        engine_media_handle_t (*open)(Host *, const char *);
        void (*close)(Host *, engine_media_handle_t);
        bool (*play)(Host *, engine_media_handle_t, bool);
        bool (*seek)(Host *, engine_media_handle_t, int64_t);
        void (*volume)(Host *, engine_media_handle_t, double);
        bool (*state)(Host *, engine_media_handle_t, MediaState *);
        bool (*read)(Host *, engine_media_handle_t, uint8_t *, size_t, uint32_t,
                     uint32_t);
    };
    extern "C" void mj_install_media(MajiroGame *, const MediaApi *);
} // namespace
void InstallMajiroMedia(MajiroGame *game,
                        const engine_runtime_host_v1_t &host) {
    auto *media = static_cast<Host *>(host.reserved_ptr[1]);
    if(!media || media->struct_size < offsetof(Host, reserved_u64) ||
       media->api_version != ENGINE_RUNTIME_MEDIA_HOST_API_VERSION ||
       !media->open || !media->destroy || !media->play || !media->pause ||
       !media->seek || !media->set_volume || !media->get_state ||
       !media->read_frame_rgba)
        return;
    const MediaApi api{
        media,
        [](Host *h, const char *path) -> engine_media_handle_t {
            engine_media_handle_t player = nullptr;
            return h->open(h->user_data, path, &player) == ENGINE_RESULT_OK
                ? player
                : nullptr;
        },
        [](Host *h, engine_media_handle_t player) {
            if(h->struct_size >= offsetof(Host, reserved_ptr) && h->retire &&
               h->retire(h->user_data, player) == ENGINE_RESULT_OK)
                return;
            h->destroy(h->user_data, player);
        },
        [](Host *h, engine_media_handle_t player, bool start) {
            return (start ? h->play : h->pause)(h->user_data, player) ==
                ENGINE_RESULT_OK;
        },
        [](Host *h, engine_media_handle_t player, int64_t position) {
            return h->seek(h->user_data, player, position) == ENGINE_RESULT_OK;
        },
        [](Host *h, engine_media_handle_t player, double volume) {
            h->set_volume(h->user_data, player, volume);
        },
        [](Host *h, engine_media_handle_t player, MediaState *out) {
            engine_media_state_t state{};
            state.struct_size = sizeof(state);
            if(h->get_state(h->user_data, player, &state) != ENGINE_RESULT_OK)
                return false;
            *out = { state.status,      state.width,       state.height,
                     state.frame_ready, state.position_ms, state.frame_serial };
            return true;
        },
        [](Host *h, engine_media_handle_t player, uint8_t *out, size_t size,
           uint32_t width, uint32_t height) {
            engine_frame_desc_t frame{};
            frame.struct_size = sizeof(frame);
            return h->read_frame_rgba(h->user_data, player, out, size,
                                      &frame) == ENGINE_RESULT_OK &&
                frame.width == width && frame.height == height &&
                frame.stride_bytes == width * 4 &&
                frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888;
        },
    };
    mj_install_media(game, &api);
}
