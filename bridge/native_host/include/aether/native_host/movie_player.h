#pragma once

#include "engine_api.h"

#include <memory>
#include <string_view>

namespace aether::native_host {

class VideoSubtitles;

// Decodes a local clip. The host owns the clock and publishes the borrowed
// RGBA frame before the next Tick, Open, or Close on its serialized queue.
class MoviePlayer {
public:
    enum class State { Idle, Playing, Ended, Error };

    MoviePlayer();
    ~MoviePlayer();
    bool Open(const char *path);
    void Close();
    void SetPaused(bool paused);
    bool SetVolume(double volume);
    bool SetRate(double rate);
    double Rate() const;
    bool Seek(int64_t position_ms);
    State Tick(uint32_t elapsed_ms);
    State status() const;
    int64_t PositionMs() const;
    int64_t DurationMs() const;
    bool Seekable() const;
    bool Paused() const;
    bool HasAudio() const;
    std::string_view error() const;
    const uint8_t *Frame(engine_frame_desc_t &description) const;
    void LoadSubtitleTracks(VideoSubtitles &subtitles, const char *path) const;

private:
    struct Playback;
    std::unique_ptr<Playback> playback_;
    uint64_t frame_base_ = 0;
};

} // namespace aether::native_host
