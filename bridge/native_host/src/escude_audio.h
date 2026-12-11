#pragma once

#include "aether/native_host/runtime_session.h"

#include <memory>
#include <string_view>

namespace aether::native_host {

class EscudeAudio {
public:
    explicit EscudeAudio(engine_handle_t engine);
    ~EscudeAudio();

    void Handle(std::string_view payload);
    void Tick();
    void SetPaused(bool paused);

private:
    struct State;
    std::unique_ptr<State> state_;
};

} // namespace aether::native_host
