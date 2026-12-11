#pragma once

#include "aether/native_host/platform_requests.h"
#include "aether/native_host/yuris_flash_playback.h"

namespace aether::native_host {

class MobileYurisFlash {
public:
    MobileYurisFlash(engine_handle_t engine, const std::filesystem::path &game,
                     const std::filesystem::path &cache, const std::filesystem::path &godot_user,
                     const char *font);
    ~MobileYurisFlash();

    bool Handle(const PlatformRequest &request);
    void SetGamePaused(bool paused);
    void Tick(uint32_t elapsed_ms);

    uint64_t Revision() const { return visual_.Revision(); }
    void Composite(uint8_t *pixels, const engine_frame_desc_t &frame) const {
        visual_.Composite(pixels, frame);
    }

private:
    struct Audio;

    void Close();
    void Fail(const char *detail);

    engine_handle_t engine_;
    YurisFlashPlayback visual_;
    std::unique_ptr<Audio> audio_;
};

} // namespace aether::native_host
