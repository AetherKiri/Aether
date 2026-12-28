#pragma once

#include <cstdint>

namespace aetherkiri::siglus {

// Registers the siglus_rs backend with the shared engine runtime dispatcher.
// Registration is process-wide and idempotent; hosts should call it before
// creating their first engine handle.
void RegisterRuntimeProvider();

#if defined(__APPLE__)
// The host installs these before creating a runtime and clears them at
// shutdown. Without a texture importer SharedFrame keeps the CPU path.
struct SharedFrameCallbacks {
    void (*release_texture)(uint64_t);
    uint64_t (*import_apple_pixel_buffer)(void *, uint32_t, uint32_t);
    bool (*prepare_for_native_write)(uint64_t);
    bool (*publish_native_write)(uint64_t);
};
void RegisterSharedFrameCallbacks(SharedFrameCallbacks callbacks);
#endif

}  // namespace aetherkiri::siglus
