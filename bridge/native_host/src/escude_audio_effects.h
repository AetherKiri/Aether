#pragma once

#include <array>
#include <memory>
#include <string_view>

namespace aether::native_host {

class EscudeAudioEffects {
public:
    using Stereo = std::array<float, 2>;

    EscudeAudioEffects(std::string_view fields, int sample_rate);
    ~EscudeAudioEffects();

    Stereo Process(Stereo input) noexcept;
    int TailFrames() const noexcept;

private:
    struct State;
    std::unique_ptr<State> state_;
};

} // namespace aether::native_host
