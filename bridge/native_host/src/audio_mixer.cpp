#include "audio_mixer.h"

#include <SDL.h>

#include <algorithm>
#include <cmath>

namespace aether::native_host {
namespace {

void ApplyVolume(int channel, float gain) {
    Mix_Volume(channel, static_cast<int>(std::lround(std::clamp(gain, 0.0f, 1.0f) * MIX_MAX_VOLUME)));
}

void ApplyPan(int channel, float pan) {
    pan = std::clamp(pan, -1.0f, 1.0f);
    const auto left = static_cast<Uint8>(std::lround(255.0f * (1.0f - std::max(0.0f, pan))));
    const auto right = static_cast<Uint8>(std::lround(255.0f * (1.0f + std::min(0.0f, pan))));
    Mix_SetPanning(channel, left, right);
}

} // namespace

AudioMixer::~AudioMixer() { Close(); }

bool AudioMixer::Open() {
    if (opened_) return true;
    if (Mix_QuerySpec(nullptr, nullptr, nullptr) || SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) return false;
    if (Mix_OpenAudioDevice(48000, AUDIO_S16SYS, 2, 1024, nullptr, 0) != 0) {
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
        return false;
    }
    opened_ = true;
    if (Mix_AllocateChannels(static_cast<int>(voices_.size())) != static_cast<int>(voices_.size())) {
        Close();
        return false;
    }
    return true;
}

void AudioMixer::Close() {
    if (opened_) {
        for (int channel = 0; channel < static_cast<int>(voices_.size()); ++channel) {
            if (voices_[channel].clip) Release(channel);
        }
        Mix_CloseAudio();
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
        opened_ = false;
    }
    paused_ = false;
}

AudioMixer::VoiceID AudioMixer::Play(const char *path, bool loop, float gain, float pan,
                                    uint32_t fade_ms) {
    if (!path || !*path || !Open()) return 0;
    const auto free_voice = std::find_if(voices_.begin(), voices_.end(),
        [](const Voice &voice) { return !voice.clip; });
    if (free_voice == voices_.end()) return 0;
    const int channel = static_cast<int>(free_voice - voices_.begin());
    auto &voice = *free_voice;
    voice.clip.reset(Mix_LoadWAV(path));
    if (!voice.clip) return 0;
    voice.id = ++next_id_;
    voice.level = fade_ms ? 0.0f : gain;
    if (fade_ms) SetFade(channel, gain, fade_ms, false);
    ApplyVolume(channel, voice.level);
    if (Mix_PlayChannel(channel, voice.clip.get(), loop ? -1 : 0) < 0) {
        Release(channel);
        return 0;
    }
    ApplyPan(channel, pan);
    if (paused_) Mix_Pause(channel);
    return voice.id;
}

int AudioMixer::Find(VoiceID id) const {
    if (!id) return -1;
    const auto found = std::find_if(voices_.begin(), voices_.end(),
        [id](const Voice &voice) { return voice.id == id; });
    return found == voices_.end() ? -1 : static_cast<int>(found - voices_.begin());
}

void AudioMixer::SetFade(int channel, float gain, uint32_t duration, bool stopping) {
    auto &voice = voices_[channel];
    voice.from = voice.level;
    voice.to = gain;
    voice.elapsed = 0;
    voice.duration = duration;
    voice.stopping = stopping;
    if (!duration) {
        voice.level = gain;
        ApplyVolume(channel, gain);
    }
}

void AudioMixer::Stop(VoiceID id, uint32_t fade_ms) {
    const int channel = Find(id);
    if (channel < 0) return;
    if (!fade_ms) Release(channel);
    else SetFade(channel, 0.0f, fade_ms, true);
}

void AudioMixer::SetLevel(VoiceID id, float gain, float pan, uint32_t fade_ms) {
    const int channel = Find(id);
    if (channel < 0) return;
    ApplyPan(channel, pan);
    SetFade(channel, gain, fade_ms, false);
}

bool AudioMixer::Playing(VoiceID id) const {
    const int channel = Find(id);
    return channel >= 0 && Mix_Playing(channel) != 0;
}

void AudioMixer::SetPaused(bool paused) {
    paused_ = paused;
    if (!opened_) return;
    for (int channel = 0; channel < static_cast<int>(voices_.size()); ++channel) {
        if (!voices_[channel].clip) continue;
        if (paused) Mix_Pause(channel);
        else Mix_Resume(channel);
    }
}

void AudioMixer::Tick(uint32_t elapsed_ms) {
    if (paused_) return;
    for (int channel = 0; channel < static_cast<int>(voices_.size()); ++channel) {
        auto &voice = voices_[channel];
        if (!voice.clip) continue;
        if (!Mix_Playing(channel)) {
            Release(channel);
            continue;
        }
        if (voice.elapsed == voice.duration) continue;
        voice.elapsed += std::min(elapsed_ms, voice.duration - voice.elapsed);
        const float weight = static_cast<float>(voice.elapsed) / voice.duration;
        voice.level = voice.from + (voice.to - voice.from) * weight;
        ApplyVolume(channel, voice.level);
        if (voice.stopping && voice.elapsed == voice.duration) Release(channel);
    }
}

void AudioMixer::Release(int channel) {
    Mix_HaltChannel(channel);
    voices_[channel] = Voice{};
}

} // namespace aether::native_host
