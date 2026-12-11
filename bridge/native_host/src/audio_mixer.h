#pragma once

#include <SDL_mixer.h>

#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

namespace aether::native_host {

// A session owns the mixer. Voice IDs stay distinct when SDL reuses a channel.
class AudioMixer {
public:
    using VoiceID = uint64_t;

    explicit AudioMixer(size_t capacity = 32) : voices_(capacity) {}
    ~AudioMixer();
    AudioMixer(const AudioMixer &) = delete;
    AudioMixer &operator=(const AudioMixer &) = delete;

    bool Open();
    void Close();
    VoiceID Play(const char *path, bool loop, float gain, float pan, uint32_t fade_ms,
                 double start_seconds = 0);
    bool Seek(VoiceID voice, double seconds);
    void Stop(VoiceID voice, uint32_t fade_ms = 0);
    void SetLevel(VoiceID voice, float gain, float pan, uint32_t fade_ms);
    bool Playing(VoiceID voice) const;
    void SetPaused(bool paused);
    void SetVoicePaused(VoiceID voice, bool paused);
    void Tick(uint32_t elapsed_ms);

private:
    struct Voice {
        std::unique_ptr<Mix_Chunk, decltype(&Mix_FreeChunk)> clip{nullptr, Mix_FreeChunk};
        Mix_Chunk slice{};
        VoiceID id = 0;
        float level = 0;
        float pan = 0;
        float from = 0;
        float to = 0;
        uint32_t elapsed = 0;
        uint32_t duration = 0;
        Uint32 loop_offset = 0;
        bool stopping = false;
        bool paused = false;
        bool loop = false;
        bool waiting_to_start = false;
    };

    bool Start(int channel, double seconds);
    bool PlayPrepared(int channel);
    void UpdatePause(int channel);
    int Find(VoiceID id) const;
    void SetFade(int channel, float gain, uint32_t duration, bool stopping);
    void Release(int channel);

    // Keep room for BGM, effects and voice while older streams fade out.
    std::vector<Voice> voices_;
    VoiceID next_id_ = 0;
    bool opened_ = false;
    bool paused_ = false;
};

} // namespace aether::native_host
