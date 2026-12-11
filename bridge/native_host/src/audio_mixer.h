#pragma once

#include <SDL_mixer.h>

#include <array>
#include <cstdint>
#include <memory>

namespace aether::native_host {

// A session owns the mixer. Voice IDs stay distinct when SDL reuses a channel.
class AudioMixer {
public:
    using VoiceID = uint64_t;

    AudioMixer() = default;
    ~AudioMixer();
    AudioMixer(const AudioMixer &) = delete;
    AudioMixer &operator=(const AudioMixer &) = delete;

    bool Open();
    void Close();
    VoiceID Play(const char *path, bool loop, float gain, float pan, uint32_t fade_ms);
    void Stop(VoiceID voice, uint32_t fade_ms = 0);
    void SetLevel(VoiceID voice, float gain, float pan, uint32_t fade_ms);
    bool Playing(VoiceID voice) const;
    void SetPaused(bool paused);
    void Tick(uint32_t elapsed_ms);

private:
    struct Voice {
        std::unique_ptr<Mix_Chunk, decltype(&Mix_FreeChunk)> clip{nullptr, Mix_FreeChunk};
        VoiceID id = 0;
        float level = 0;
        float from = 0;
        float to = 0;
        uint32_t elapsed = 0;
        uint32_t duration = 0;
        bool stopping = false;
    };

    int Find(VoiceID id) const;
    void SetFade(int channel, float gain, uint32_t duration, bool stopping);
    void Release(int channel);

    // Keep room for BGM, effects and voice while older streams fade out.
    std::array<Voice, 32> voices_;
    VoiceID next_id_ = 0;
    bool opened_ = false;
    bool paused_ = false;
};

} // namespace aether::native_host
