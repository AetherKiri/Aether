#include "escude_clip_playback.h"

#include "audio_clip.h"
#include "escude_audio_effects.h"

#include <AL/alext.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <mutex>

namespace aether::native_host {
namespace {

constexpr ALsizei render_rate = 48000;

} // namespace

struct EscudeClipPlayback::RenderState {
    explicit RenderState(PcmAudioClip pcm) : clip(std::move(pcm)) {}

    size_t Frames() const { return clip.samples.size() / 2; }

    double Position(int milliseconds) const {
        return std::clamp(milliseconds * (clip.sample_rate / 1000.0), 0.0, double(Frames() - 1));
    }

    bool Playing() const noexcept {
        return !exhausted.load(std::memory_order_relaxed) && !stream_paused;
    }

    EscudeAudioEffects::Stereo Read() noexcept {
        const auto current = static_cast<size_t>(position);
        const auto next = current + 1 < Frames() ? current + 1 : (looping ? loop_start : current);
        const auto ratio = static_cast<float>(position - current);
        const auto interpolate = [&](size_t side) {
            return (clip.samples[2 * current + side] * (1 - ratio) +
                clip.samples[2 * next + side] * ratio) * (gain / 32768);
        };
        const float left = interpolate(0), right = interpolate(1);
        const float to_right = std::max(0.f, pan), to_left = std::max(0.f, -pan);
        position += pitch * clip.sample_rate / render_rate;
        if (position >= Frames()) {
            if (looping) {
                position = loop_start + std::fmod(position - Frames(), Frames() - loop_start);
            } else {
                exhausted.store(true, std::memory_order_relaxed);
            }
        }
        return {left * (1 - to_right) + right * to_left,
            right * (1 - to_left) + left * to_right};
    }

    static ALsizei AL_APIENTRY Fill(ALvoid *user, ALvoid *output, ALsizei bytes) noexcept {
        auto &state = *static_cast<RenderState *>(user);
        auto *samples = static_cast<float *>(output);
        const auto frames = bytes / (2 * sizeof(float));
        // Never wait for the game thread or allocate while the mixer runs.
        const std::unique_lock guard(state.mutex, std::try_to_lock);
        if (!guard.owns_lock()) {
            std::fill_n(samples, frames * 2, 0.0f);
            return static_cast<ALsizei>(frames * 2 * sizeof(float));
        }
        auto *effects = state.effects.get();
        const int tail = effects ? effects->TailFrames() : 0;
        size_t rendered = 0;
        for (; rendered < frames; ++rendered) {
            const bool playing = state.Playing();
            if (!playing && state.tail_frames == 0) break;
            EscudeAudioEffects::Stereo frame{};
            if (playing) frame = state.Read();
            if (frame[0] != 0 || frame[1] != 0) {
                state.tail_frames = tail;
            } else if (state.tail_frames > 0) {
                --state.tail_frames;
            }
            if (effects) frame = effects->Process(frame);
            samples[2 * rendered] = std::isfinite(frame[0]) ? frame[0] : 0;
            samples[2 * rendered + 1] = std::isfinite(frame[1]) ? frame[1] : 0;
        }
        // The game thread retires the physical source. OpenAL must not
        // retire it during a concurrent logical play or resume request.
        state.drained = rendered == 0;
        std::fill_n(samples + 2 * rendered, 2 * (frames - rendered), 0.0f);
        return static_cast<ALsizei>(frames * 2 * sizeof(float));
    }

    PcmAudioClip clip;
    std::mutex mutex;
    std::unique_ptr<EscudeAudioEffects> effects;
    std::atomic<bool> exhausted{true};
    double position = 0;
    size_t loop_start = 0;
    int tail_frames = 0;
    bool looping = false;
    bool stream_paused = false;
    bool drained = true;
    float gain = 1, pan = 0, pitch = 1;
};

EscudeClipPlayback::EscudeClipPlayback() = default;
EscudeClipPlayback::~EscudeClipPlayback() = default;

void EscudeClipPlayback::Release() {
    if (source) {
        alSourceStop(source);
        alDeleteSources(1, &source);
    }
    if (buffer_) alDeleteBuffers(1, &buffer_);
    render_.reset();
    source = buffer_ = 0;
    mixing_ = started = paused = false;
}

bool EscudeClipPlayback::Load(const char *path) {
    const auto callback = reinterpret_cast<LPALBUFFERCALLBACKSOFT>(alGetProcAddress("alBufferCallbackSOFT"));
    if (!callback) return false;
    auto pcm = DecodeAudioClip(path);
    if (!pcm || pcm->samples.size() < 2 || pcm->sample_rate <= 0) return false;
    render_ = std::make_unique<RenderState>(std::move(*pcm));
    alGenBuffers(1, &buffer_);
    callback(buffer_, AL_FORMAT_STEREO_FLOAT32, render_rate, RenderState::Fill, render_.get());
    alGenSources(1, &source);
    alSourcei(source, AL_BUFFER, static_cast<ALint>(buffer_));
    if (alGetError() == AL_NO_ERROR) return true;
    Release();
    return false;
}

void EscudeClipPlayback::SetControls(float gain, float pan, float pitch) {
    const std::lock_guard guard(render_->mutex);
    render_->gain = gain;
    render_->pan = pan;
    render_->pitch = pitch;
}

void EscudeClipPlayback::SetLoopStart(int milliseconds) {
    const std::lock_guard guard(render_->mutex);
    render_->loop_start = static_cast<size_t>(render_->Position(milliseconds));
}

void EscudeClipPlayback::SetLooping(bool looping) {
    const std::lock_guard guard(render_->mutex);
    render_->looping = looping;
}

void EscudeClipPlayback::SetEffects(std::string_view fields) {
    auto effects = fields.empty() ? nullptr : std::make_unique<EscudeAudioEffects>(fields, render_rate);
    {
        const std::lock_guard guard(render_->mutex);
        render_->effects.swap(effects);
        render_->tail_frames = 0;
    }
    TickBus();
}

void EscudeClipPlayback::Play(int milliseconds) {
    {
        const std::lock_guard guard(render_->mutex);
        render_->position = render_->Position(milliseconds);
        render_->exhausted.store(false, std::memory_order_relaxed);
        render_->stream_paused = false;
    }
    started = true;
    paused = false;
    TickBus();
}

void EscudeClipPlayback::Stop() {
    {
        const std::lock_guard guard(render_->mutex);
        render_->exhausted.store(true, std::memory_order_relaxed);
        render_->stream_paused = false;
        if (render_->tail_frames == 0) render_->drained = true;
    }
    started = paused = false;
    TickBus();
}

void EscudeClipPlayback::Seek(int milliseconds) {
    const std::lock_guard guard(render_->mutex);
    if (!started || render_->exhausted.load(std::memory_order_relaxed)) return;
    render_->position = render_->Position(milliseconds);
}

void EscudeClipPlayback::SetPaused(bool should_pause) {
    if (host_paused_ == should_pause) return;
    host_paused_ = should_pause;
    if (!source) return;
    if (mixing_) {
        if (should_pause) alSourcePause(source);
        else alSourcePlay(source);
    } else if (!should_pause) {
        TickBus();
    }
}

void EscudeClipPlayback::SetStreamPaused(bool should_pause) {
    {
        const std::lock_guard guard(render_->mutex);
        render_->stream_paused = should_pause;
    }
    TickBus();
}

void EscudeClipPlayback::TickBus() {
    if (!source) return;
    bool active, drained;
    {
        const std::lock_guard guard(render_->mutex);
        active = render_->Playing() || render_->tail_frames > 0;
        drained = render_->drained;
    }
    if (active && !host_paused_ && !mixing_) {
        alSourcePlay(source);
        mixing_ = true;
    } else if (!active && drained && mixing_) {
        // Let the mixer consume the last pull, including a dry clip at EOF.
        alSourceStop(source);
        mixing_ = false;
    }
}

bool EscudeClipPlayback::Finished() const {
    // Delay/reverb tails can finish through the bus after the clip reports end.
    if (render_->exhausted.load(std::memory_order_relaxed)) return true;
    ALint status = 0;
    alGetSourcei(source, AL_SOURCE_STATE, &status);
    return status == AL_STOPPED;
}

} // namespace aether::native_host
