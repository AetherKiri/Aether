#pragma once

#include "aether/native_host/platform_requests.h"

#include <memory>
#include <string_view>

namespace aether::native_host {

// Interprets the existing provider movie protocols. Destroy before releasing
// the engine handle. The frame is borrowed from the session queue.
class RuntimeMovies {
public:
    static std::unique_ptr<RuntimeMovies> Create(engine_handle_t engine, std::string_view runtime);
    ~RuntimeMovies();
    bool Handle(const PlatformRequest &request);
    bool SkipOnPointerDown();
    void Tick(uint32_t elapsed_ms);
    void SetPaused(bool paused);
    const uint8_t *Frame(engine_frame_desc_t &description) const;

private:
    struct Playback;
    RuntimeMovies(engine_handle_t engine, std::string_view runtime);
    std::unique_ptr<Playback> playback_;
};

} // namespace aether::native_host
