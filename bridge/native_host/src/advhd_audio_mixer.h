#pragma once

#include <cstdint>
#include <memory>

namespace aether::native_host {

class AdvhdAudioMixer {
public:
    using VoiceID = uint64_t;

    explicit AdvhdAudioMixer(bool offline = false);
    ~AdvhdAudioMixer();

    VoiceID Play(const char *path, bool loop, float gain, float pan, uint32_t fade_ms);
    void Stop(VoiceID voice, uint32_t fade_ms = 0);
    void SetLevel(VoiceID voice, float gain, float pan, uint32_t fade_ms);
    bool Playing(VoiceID voice) const;
    void SetPaused(bool paused);
    void SetVoicePaused(VoiceID voice, bool paused);
    void Tick(uint32_t elapsed_ms);
    bool Seek(VoiceID voice, double seconds);
    bool SetSpeed(VoiceID voice, double speed);

    // Exercise the same audio graph without opening a hardware output.
    bool RenderOffline(uint32_t frames, float *left, float *right);

private:
    struct State;
    std::unique_ptr<State> state_;
};

} // namespace aether::native_host
