#include "clip_playback.h"
#include "audio_clip.h"

#include <algorithm>
#include <cmath>
#include <cstdint>

namespace aether::native_host {

CurrentAudioContext::CurrentAudioContext(ALCdevice *device, ALCcontext *context) {
    if (!device || !context) return;
#if defined(__EMSCRIPTEN__)
    // The Web shim proxies OpenAL to one browser thread.
    previous_ = alcGetCurrentContext();
    active_ = alcMakeContextCurrent(context) == ALC_TRUE;
#else
    set_ = reinterpret_cast<PFNALCSETTHREADCONTEXTPROC>(alcGetProcAddress(device, "alcSetThreadContext"));
    const auto get = reinterpret_cast<PFNALCGETTHREADCONTEXTPROC>(
        alcGetProcAddress(device, "alcGetThreadContext"));
    if (set_ && get) {
        previous_ = get();
        active_ = set_(context) == ALC_TRUE;
    }
#endif
}

CurrentAudioContext::~CurrentAudioContext() {
    if (!active_) return;
#if defined(__EMSCRIPTEN__)
    alcMakeContextCurrent(previous_);
#else
    set_(previous_);
#endif
}

ClipAudioContext::~ClipAudioContext() {
    if (context_) alcDestroyContext(context_);
    if (device_) alcCloseDevice(device_);
}

bool ClipAudioContext::Open() {
    if (context_) return true;
    if (!device_) device_ = alcOpenDevice(nullptr);
    if (!device_) return false;
    context_ = alcCreateContext(device_, nullptr);
#if defined(__EMSCRIPTEN__)
    if (const auto current = MakeCurrent(); current) {
        // Emscripten starts with zero listener vectors. Give relative sources
        // the OpenAL default basis so that their pan reaches Web Audio.
        constexpr ALfloat orientation[] = {0, 0, -1, 0, 1, 0};
        alListenerfv(AL_ORIENTATION, orientation);
    }
#endif
    return context_ != nullptr;
}

void ClipPlayback::Release() {
    if (source) alDeleteSources(1, &source);
    if (buffer) alDeleteBuffers(1, &buffer);
    *this = {};
}

bool ClipPlayback::Load(const char *path, bool measure_levels) {
    const auto pcm = DecodeAudioClip(path);
    if (!pcm) return false;
    alGenBuffers(1, &buffer);
    alGenSources(1, &source);
    alBufferData(buffer, AL_FORMAT_STEREO16, pcm->samples.data(),
        static_cast<ALsizei>(pcm->samples.size() * sizeof(int16_t)), pcm->sample_rate);
    alSourcei(source, AL_BUFFER, static_cast<ALint>(buffer));
    alSourcei(source, AL_SOURCE_RELATIVE, AL_TRUE);
    alSourcef(source, AL_ROLLOFF_FACTOR, 0.0f);
    if (alGetError() != AL_NO_ERROR) {
        Release();
        return false;
    }
    sample_rate = pcm->sample_rate;
    frames = static_cast<int>(pcm->samples.size() / 2);
    if (measure_levels) {
        peak_window_ = std::max(1, sample_rate / 100);
        peaks_.resize((frames + peak_window_ - 1) / peak_window_);
        for (int frame = 0; frame < frames; ++frame) {
            auto &peak = peaks_[frame / peak_window_];
            for (int side = 0; side < 2; ++side) {
                peak[side] = std::max(peak[side], std::abs(pcm->samples[size_t(frame) * 2 + side]));
            }
        }
    }
    return true;
}

int ClipPlayback::FrameAt(int milliseconds) const {
    const int64_t position = int64_t(milliseconds) * sample_rate / 1000;
    return static_cast<int>(std::clamp<int64_t>(position, 0, frames - 1));
}

void ClipPlayback::SetLoopStart(int milliseconds) {
    const int start = FrameAt(milliseconds);
    if (loop_start == start || alIsExtensionPresent("AL_SOFT_loop_points") != AL_TRUE) return;
    ALint position = 0, status = 0;
    alGetSourcei(source, AL_SOURCE_STATE, &status);
    alGetSourcei(source, AL_SAMPLE_OFFSET, &position);
    alSourceStop(source);
    alSourcei(source, AL_BUFFER, 0);
    const ALint points[] = {start, frames};
    alBufferiv(buffer, AL_LOOP_POINTS_SOFT, points);
    alSourcei(source, AL_BUFFER, static_cast<ALint>(buffer));
    alSourcei(source, AL_SAMPLE_OFFSET, position);
    if (status == AL_PLAYING || status == AL_PAUSED) alSourcePlay(source);
    if (status == AL_PAUSED) alSourcePause(source);
    loop_start = start;
}

void ClipPlayback::SetPaused(bool should_pause) const {
    if (!started) return;
    ALint status = 0;
    alGetSourcei(source, AL_SOURCE_STATE, &status);
    if (should_pause && status == AL_PLAYING) alSourcePause(source);
    if (!should_pause && status == AL_PAUSED) alSourcePlay(source);
}

void ClipPlayback::SetControls(float gain, float pan, float pitch) {
    gain_ = gain;
    pan_ = pan;
    alSourcef(source, AL_GAIN, gain);
    alSourcef(source, AL_PITCH, pitch);
#if defined(__EMSCRIPTEN__)
    // Keep centered clips in stereo. Use the Web Audio panner for a balance
    // request, since the Web shim has no per-channel stereo angles.
    alSourcei(source, AL_SOURCE_SPATIALIZE_SOFT, pan != 0 ? AL_TRUE : AL_FALSE);
    if (pan != 0) alSource3f(source, AL_POSITION, pan, 0.0f, -std::sqrt(1.0f - pan * pan));
#else
    if (alIsExtensionPresent("AL_EXT_STEREO_ANGLES") != AL_TRUE) return;
    constexpr float quarter_turn = 1.570796327f;
    const float center = -pan * quarter_turn;
    const float width = (1.0f - std::abs(pan)) * quarter_turn / 3.0f;
    const ALfloat angles[] = {center + width, center - width};
    alSourcefv(source, AL_STEREO_ANGLES, angles);
#endif
}

bool ClipPlayback::Finished() const {
    ALint status = 0;
    alGetSourcei(source, AL_SOURCE_STATE, &status);
    return status == AL_STOPPED;
}

void ClipPlayback::Play(int position_ms) {
    alSourceRewind(source);
    Seek(position_ms);
    alSourcePlay(source);
    started = true;
    paused = false;
}

void ClipPlayback::Stop() {
    alSourceStop(source);
    started = false;
    paused = false;
}

void ClipPlayback::Seek(int position_ms) {
    alSourcei(source, AL_SAMPLE_OFFSET, FrameAt(position_ms));
}

void ClipPlayback::SetLooping(bool looping) {
    alSourcei(source, AL_LOOPING, looping ? AL_TRUE : AL_FALSE);
}

std::array<int, 2> ClipPlayback::Level() const {
    ALint status = 0, frame = 0;
    alGetSourcei(source, AL_SOURCE_STATE, &status);
    if (status != AL_PLAYING || peaks_.empty()) return {};
    alGetSourcei(source, AL_SAMPLE_OFFSET, &frame);
    const auto index = std::clamp(frame / peak_window_, 0, static_cast<int>(peaks_.size()) - 1);
    const auto &peak = peaks_[index];
    const auto amplitude = [&](int side, float pan) {
        return std::clamp(static_cast<int>(std::lround(peak[side] * gain_ * (1 - std::max(0.f, pan)))), 0, 32767);
    };
    return {amplitude(0, pan_), amplitude(1, -pan_)};
}

} // namespace aether::native_host
