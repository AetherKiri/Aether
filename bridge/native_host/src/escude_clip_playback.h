#pragma once

#include <AL/al.h>

#include <memory>
#include <string_view>

namespace aether::native_host {

// The audio context must keep this clip alive until its source is released.
class EscudeClipPlayback {
public:
    EscudeClipPlayback();
    ~EscudeClipPlayback();
    EscudeClipPlayback(const EscudeClipPlayback &) = delete;
    EscudeClipPlayback &operator=(const EscudeClipPlayback &) = delete;

    void Release();
    bool Load(const char *path);
    void SetControls(float gain, float pan, float pitch);
    void SetLoopStart(int milliseconds);
    void SetLooping(bool looping);
    void SetEffects(std::string_view fields);
    void SetPaused(bool paused);
    void SetStreamPaused(bool paused);
    void TickBus();
    bool Finished() const;
    void Play(int milliseconds);
    void Stop();
    void Seek(int milliseconds);

    ALuint source = 0;
    bool started = false;
    bool paused = false;

private:
    struct RenderState;
    std::unique_ptr<RenderState> render_;
    ALuint buffer_ = 0;
    bool mixing_ = false;
    bool host_paused_ = false;
};

} // namespace aether::native_host
