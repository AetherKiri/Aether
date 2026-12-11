#pragma once

#include "aether/native_host/runtime_audio.h"

namespace aether::native_host {

class YurisAudio {
public:
    explicit YurisAudio(engine_handle_t engine);
    ~YurisAudio();
    bool Handle(const PlatformRequest &request);
    void Tick(uint32_t elapsed_ms);
    void SetPaused(bool paused);

private:
    struct State;
    std::unique_ptr<State> state_;
};

} // namespace aether::native_host
