#pragma once

#include "aether/native_host/platform_requests.h"

#include <memory>
#include <string_view>

namespace aether::native_host {

// Platform audio for providers which ask the host to play extracted clips.
// Call on the same serialized queue as the engine and destroy before closing it.
class RuntimeAudio {
public:
    // For other providers the factory leaves their own audio paths in control.
    static std::unique_ptr<RuntimeAudio> Create(engine_handle_t engine, std::string_view runtime);
    ~RuntimeAudio();
    bool Handle(const PlatformRequest &request);
    void Tick(uint32_t elapsed_ms);
    void SetPaused(bool paused);

private:
    struct State;
    RuntimeAudio(engine_handle_t engine, std::string_view runtime);
    std::unique_ptr<State> state_;
};

} // namespace aether::native_host
