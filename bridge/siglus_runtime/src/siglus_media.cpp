#include "siglus_media.h"
#include "siglus_ffi.h"

#include <algorithm>
#include <cstddef>

namespace aetherkiri::siglus {
namespace {
using Host = engine_runtime_media_host_v1_t;

void Close(void *ctx, void *player) {
    auto &h = *static_cast<Host *>(ctx);
    if(h.struct_size >= offsetof(Host, reserved_ptr) && h.retire &&
       h.retire(h.user_data, static_cast<engine_media_handle_t>(player)) == ENGINE_RESULT_OK)
        return;
    h.destroy(h.user_data, static_cast<engine_media_handle_t>(player));
}

void *Open(void *ctx, const char *path, double gain) {
    auto &h = *static_cast<Host *>(ctx);
    engine_media_handle_t player = nullptr;
    if(h.open(h.user_data, path, &player) != ENGINE_RESULT_OK)
        return nullptr;
    h.set_volume(h.user_data, player, gain);
    if(h.play(h.user_data, player) != ENGINE_RESULT_OK) {
        Close(ctx, player);
        return nullptr;
    }
    return player;
}

bool State(void *ctx, void *player, siglus_media_state_t *out) {
    auto &h = *static_cast<Host *>(ctx);
    engine_media_state_t state{};
    state.struct_size = sizeof(state);
    if(h.get_state(h.user_data, static_cast<engine_media_handle_t>(player), &state) != ENGINE_RESULT_OK ||
       state.status == ENGINE_MEDIA_STATUS_ERROR)
        return false;
    *out = {state.width, state.height, state.frame_ready, state.status == ENGINE_MEDIA_STATUS_ENDED,
            static_cast<uint64_t>(std::max<int64_t>(state.position_ms, 0)), state.frame_serial};
    return true;
}

bool Read(void *ctx, void *player, uint8_t *out, size_t size, uint32_t w, uint32_t h) {
    auto &host = *static_cast<Host *>(ctx);
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    return host.read_frame_rgba(host.user_data, static_cast<engine_media_handle_t>(player), out, size, &frame) == ENGINE_RESULT_OK &&
           frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888 &&
           frame.width == w && frame.height == h && frame.stride_bytes == w * 4;
}
}

void InstallMedia(void *game, const engine_runtime_host_v1_t &host) {
    auto *media = static_cast<Host *>(host.reserved_ptr[1]);
    if(!media || media->api_version != ENGINE_RUNTIME_MEDIA_HOST_API_VERSION ||
       media->struct_size < offsetof(Host, reserved_u64) || !media->open || !media->destroy ||
       !media->play || !media->pause || !media->set_volume || !media->get_state || !media->read_frame_rgba)
        return;
    const siglus_media_backend_t backend{
        media, Open, Close,
        [](void *ctx, void *player, bool paused) {
            auto &h = *static_cast<Host *>(ctx);
            (paused ? h.pause : h.play)(h.user_data, static_cast<engine_media_handle_t>(player));
        },
        [](void *ctx, void *player, double gain) {
            auto &h = *static_cast<Host *>(ctx);
            h.set_volume(h.user_data, static_cast<engine_media_handle_t>(player), gain);
        },
        State, Read,
    };
    siglus_ak_set_media_backend(game, &backend);
}
}
