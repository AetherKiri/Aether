#pragma once

#include <AL/al.h>
#include <AL/alc.h>
#include <AL/alext.h>

#include <array>
#include <vector>

namespace aether::native_host {

class CurrentAudioContext {
public:
    CurrentAudioContext(ALCdevice *device, ALCcontext *context);
    ~CurrentAudioContext();
    CurrentAudioContext(const CurrentAudioContext &) = delete;
    CurrentAudioContext &operator=(const CurrentAudioContext &) = delete;
    explicit operator bool() const { return active_; }

private:
#if !defined(__EMSCRIPTEN__)
    PFNALCSETTHREADCONTEXTPROC set_ = nullptr;
#endif
    ALCcontext *previous_ = nullptr;
    bool active_ = false;
};

class ClipAudioContext {
public:
    ClipAudioContext() = default;
    ~ClipAudioContext();
    ClipAudioContext(const ClipAudioContext &) = delete;
    ClipAudioContext &operator=(const ClipAudioContext &) = delete;
    bool Open();
    explicit operator bool() const { return context_ != nullptr; }
    CurrentAudioContext MakeCurrent() const { return {device_, context_}; }

private:
    ALCdevice *device_ = nullptr;
    ALCcontext *context_ = nullptr;
};

// A source and its buffer belong to the current OpenAL context.
struct ClipPlayback {
    ALuint buffer = 0;
    ALuint source = 0;
    int frames = 0;
    int sample_rate = 0;
    int loop_start = 0;
    bool started = false;
    bool paused = false;

    void Release();
    bool Load(const char *path, bool measure_levels = false);
    int FrameAt(int milliseconds) const;
    void SetLoopStart(int milliseconds);
    void SetControls(float gain, float pan, float pitch);
    void SetPaused(bool should_pause) const;
    bool Finished() const;
    void Play(int position_ms);
    void Stop();
    void Seek(int position_ms);
    void SetLooping(bool looping);
    std::array<int, 2> Level() const;

private:
    std::vector<std::array<int, 2>> peaks_;
    float gain_ = 1;
    float pan_ = 0;
    int peak_window_ = 1;
};

} // namespace aether::native_host
