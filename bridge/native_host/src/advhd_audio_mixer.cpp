#include "advhd_audio_mixer.h"

#include "audio_clip.h"

#include <SDL.h>

extern "C" {
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
}

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <locale>
#include <mutex>
#include <sstream>
#include <unordered_map>
#include <utility>

namespace aether::native_host {
namespace {

constexpr int kSampleRate = 48000;
constexpr int kChannels = 2;
constexpr size_t kDeviceFrames = 1024;
// Keep ahead of the device between host ticks. Its callback only mixes ready PCM.
constexpr size_t kQueueFrames = 8192;
constexpr size_t kVoiceCapacity = 1024;

struct Tempo {
    static std::unique_ptr<Tempo> Create(double speed) {
        try {
            auto tempo = std::make_unique<Tempo>();
            if (tempo->Open(speed)) return tempo;
        } catch (const std::bad_alloc &) {
        }
        return {};
    }

    ~Tempo() {
        av_frame_free(&input);
        av_frame_free(&output);
        avfilter_graph_free(&graph);
    }

    bool Open(double speed) {
        graph = avfilter_graph_alloc();
        input = av_frame_alloc();
        output = av_frame_alloc();
        if (!graph || !input || !output) return false;
        graph->nb_threads = 1;
        if (!Create(&source, "abuffer", "source",
                    "sample_rate=48000:sample_fmt=s16:channel_layout=stereo:time_base=1/48000")) return false;
        if (!Create(&sink, "abuffersink", "sink", nullptr)) return false;

        // Each atempo stage supports down to half speed. Stages above 2x skip samples.
        const bool split = speed < 0.5 || speed > 2.0;
        std::ostringstream factor;
        factor.imbue(std::locale::classic());
        factor.precision(17);
        factor << (split ? std::sqrt(speed) : speed);
        const auto rate = factor.str();
        AVFilterContext *stage = nullptr;
        if (!Create(&stage, "atempo", "tempo", rate.c_str()) || avfilter_link(source, 0, stage, 0) < 0) return false;
        if (split) {
            AVFilterContext *second = nullptr;
            if (!Create(&second, "atempo", "second", rate.c_str()) || avfilter_link(stage, 0, second, 0) < 0) return false;
            stage = second;
        }
        return avfilter_link(stage, 0, sink, 0) >= 0 && avfilter_graph_config(graph, nullptr) >= 0;
    }

    void SetPosition(size_t frame, size_t end, bool loop, double speed) {
        read_frame = frame;
        if (loop) return;
        // atempo needs a window of input even when only a few source samples remain.
        if (end - frame < kQueueFrames) padding = kQueueFrames;
        limit = static_cast<size_t>(std::ceil((end - frame) / speed));
    }

    std::pair<size_t, bool> Copy(const PcmAudioClip &clip, bool loop, int16_t *dest, size_t frames) {
        size_t written = 0;
        while (written < frames && limit) {
            if (output_offset == output->nb_samples) {
                av_frame_unref(output);
                output_offset = 0;
                const int next = av_buffersink_get_frame(sink, output);
                if (next == AVERROR(EAGAIN) && Feed(clip, loop)) continue;
                if (next < 0) return {written, true};
            }
            const auto take = std::min({frames - written, static_cast<size_t>(output->nb_samples - output_offset), limit});
            const auto *samples = reinterpret_cast<const int16_t *>(output->data[0]);
            std::copy_n(samples + output_offset * kChannels, take * kChannels, dest + written * kChannels);
            written += take;
            output_offset += static_cast<int>(take);
            limit -= take;
        }
        return {written, !limit};
    }

    // The control thread writes only to free frames. The output thread owns the read cursor.
    std::array<int16_t, kQueueFrames * kChannels> samples{};
    size_t head = 0;
    size_t queued = 0;
    bool done = false;

private:
    bool Create(AVFilterContext **context, const char *filter_name, const char *name, const char *arguments) {
        const auto *filter = avfilter_get_by_name(filter_name);
        return filter && avfilter_graph_create_filter(context, filter, name, arguments, nullptr, graph) >= 0;
    }

    bool Feed(const PcmAudioClip &clip, bool loop) {
        const size_t end = clip.samples.size() / kChannels;
        if (!loop && read_frame == end && !padding) {
            if (sent_end) return false;
            sent_end = true;
            return av_buffersrc_add_frame_flags(source, nullptr, 0) >= 0;
        }
        input->nb_samples = static_cast<int>(loop ? kDeviceFrames : std::min(kDeviceFrames, end - read_frame + padding));
        input->format = AV_SAMPLE_FMT_S16;
        input->sample_rate = kSampleRate;
        input->pts = pts;
        av_channel_layout_default(&input->ch_layout, kChannels);
        if (av_frame_get_buffer(input, 0) < 0) return false;
        auto *dest = reinterpret_cast<int16_t *>(input->data[0]);
        size_t remaining = input->nb_samples;
        while (remaining && read_frame != end) {
            const auto take = std::min(remaining, end - read_frame);
            std::copy_n(clip.samples.data() + read_frame * kChannels, take * kChannels, dest);
            read_frame += take;
            if (loop && read_frame == end) read_frame = 0;
            dest += take * kChannels;
            remaining -= take;
        }
        std::fill_n(dest, remaining * kChannels, int16_t{0});
        padding -= remaining;
        pts += input->nb_samples;
        return av_buffersrc_add_frame_flags(source, input, 0) >= 0;
    }

    AVFilterGraph *graph = nullptr;
    AVFilterContext *source = nullptr;
    AVFilterContext *sink = nullptr;
    AVFrame *input = nullptr;
    AVFrame *output = nullptr;
    int output_offset = 0;
    size_t read_frame = 0;
    size_t padding = 0;
    size_t limit = std::numeric_limits<size_t>::max();
    int64_t pts = 0;
    bool sent_end = false;
};

} // namespace

struct AdvhdAudioMixer::State {
    explicit State(bool render_offline) : offline(render_offline) {}

    ~State() {
        if (device) {
            SDL_CloseAudioDevice(device);
            SDL_QuitSubSystem(SDL_INIT_AUDIO);
        }
    }

    struct Voice {
        PcmAudioClip clip;
        std::unique_ptr<Tempo> tempo;
        double cursor = 0;
        double speed = 1;
        bool loop = false;
        bool paused = false;
        bool finished = false;
        bool retiring = false;
        float gain = 0;
        float pan = 0;
        float start_gain = 0;
        float target_gain = 0;
        uint32_t fade_total = 0;
        uint32_t fade_elapsed = 0;

        void Fade(float level, uint32_t duration) {
            start_gain = gain;
            target_gain = std::clamp(level, 0.0f, 1.0f);
            fade_total = duration;
            fade_elapsed = 0;
            if (!duration) gain = target_gain;
        }

        size_t Frames() const { return clip.samples.size() / kChannels; }
    };

    bool Open() {
        if (offline || device) return true;
        if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) return false;
        SDL_AudioSpec format{};
        format.freq = kSampleRate;
        format.format = AUDIO_F32SYS;
        format.channels = kChannels;
        format.samples = kDeviceFrames;
        format.callback = [](void *userdata, Uint8 *data, int bytes) {
            auto *samples = reinterpret_cast<float *>(data);
            static_cast<State *>(userdata)->Render(bytes / (kChannels * sizeof(float)), samples, samples + 1, kChannels);
        };
        format.userdata = this;
        device = SDL_OpenAudioDevice(nullptr, 0, &format, nullptr, 0);
        if (!device) {
            SDL_QuitSubSystem(SDL_INIT_AUDIO);
            return false;
        }
        SDL_PauseAudioDevice(device, 0);
        return true;
    }

    Voice *Find(VoiceID id) {
        const auto found = voices.find(id);
        return found != voices.end() ? &found->second : nullptr;
    }

    void Fill(Voice &voice) {
        auto *tempo = voice.tempo.get();
        if (!tempo) return;
        size_t head, free;
        {
            std::lock_guard lock(mutex);
            if (tempo->done || tempo->queued == kQueueFrames || paused || voice.paused) return;
            head = (tempo->head + tempo->queued) % kQueueFrames;
            free = kQueueFrames - tempo->queued;
        }
        const auto first = std::min(free, kQueueFrames - head);
        auto [count, done] = tempo->Copy(voice.clip, voice.loop, tempo->samples.data() + head * kChannels, first);
        if (!done && first < free) {
            const auto [wrapped, end] = tempo->Copy(voice.clip, voice.loop, tempo->samples.data(), free - first);
            count += wrapped;
            done = end;
        }
        std::lock_guard lock(mutex);
        tempo->queued += count;
        tempo->done = done;
    }

    void Render(size_t frames, float *left, float *right, size_t stride) {
        for (size_t i = 0; i < frames; ++i) left[i * stride] = right[i * stride] = 0;
        const std::lock_guard lock(mutex);
        if (paused) return;
        for (auto &entry : voices) {
            auto &voice = entry.second;
            if (voice.paused || voice.finished) continue;
            auto *tempo = voice.tempo.get();
            const auto end = voice.Frames();
            size_t read = tempo ? tempo->head : static_cast<size_t>(voice.cursor);
            const auto *samples = tempo ? tempo->samples.data() : voice.clip.samples.data();
            const size_t length = tempo ? kQueueFrames : end;
            const auto available = tempo ? tempo->queued : (voice.loop ? frames : end - read);
            const auto count = std::min(available, frames);
            const float left_gain = voice.gain * (1 - std::max(0.0f, voice.pan)) / 32768.0f;
            const float right_gain = voice.gain * (1 + std::min(0.0f, voice.pan)) / 32768.0f;
            for (size_t i = 0; i < count; ++i) {
                left[i * stride] += samples[read * kChannels] * left_gain;
                right[i * stride] += samples[read * kChannels + 1] * right_gain;
                if (++read == length) read = 0;
            }
            if (tempo) {
                tempo->head = read;
                tempo->queued -= count;
                voice.finished = tempo->done && !tempo->queued;
            } else {
                voice.finished = !voice.loop && count == available;
            }
            voice.cursor += count * voice.speed;
            if (voice.loop) voice.cursor = std::fmod(voice.cursor, static_cast<double>(end));
            else voice.cursor = std::min(voice.cursor, static_cast<double>(end));
        }
        for (size_t i = 0; i < frames; ++i) {
            left[i * stride] = std::clamp(left[i * stride], -1.0f, 1.0f);
            right[i * stride] = std::clamp(right[i * stride], -1.0f, 1.0f);
        }
    }

    // Playback controls and FFmpeg run on the host's session thread. The SDL
    // callback shares voice state under this lock and never calls the decoder.
    std::mutex mutex;
    std::unordered_map<VoiceID, Voice> voices;
    SDL_AudioDeviceID device = 0;
    VoiceID next_id = 0;
    bool paused = false;
    bool offline;
};

AdvhdAudioMixer::AdvhdAudioMixer(bool offline) : state_(std::make_unique<State>(offline)) {}
AdvhdAudioMixer::~AdvhdAudioMixer() = default;

AdvhdAudioMixer::VoiceID AdvhdAudioMixer::Play(const char *path, bool loop, float gain, float pan, uint32_t fade_ms) {
    if (!path || !*path || state_->voices.size() >= kVoiceCapacity) return 0;
    try {
        auto clip = DecodeAudioClip(path, kSampleRate);
        if (!clip || !state_->Open()) return 0;
        State::Voice voice;
        voice.clip = std::move(*clip);
        voice.loop = loop;
        voice.pan = std::clamp(pan, -1.0f, 1.0f);
        voice.Fade(gain, fade_ms);
        const std::lock_guard lock(state_->mutex);
        const auto id = ++state_->next_id;
        state_->voices.emplace(id, std::move(voice));
        return id;
    } catch (const std::bad_alloc &) {
        return 0;
    }
}

void AdvhdAudioMixer::Stop(VoiceID id, uint32_t fade_ms) {
    const std::lock_guard lock(state_->mutex);
    auto *voice = state_->Find(id);
    if (!voice) return;
    if (!fade_ms || voice->paused || voice->finished) state_->voices.erase(id);
    else {
        voice->retiring = true;
        voice->Fade(0, fade_ms);
    }
}

void AdvhdAudioMixer::SetLevel(VoiceID id, float gain, float pan, uint32_t fade_ms) {
    const std::lock_guard lock(state_->mutex);
    auto *voice = state_->Find(id);
    if (!voice) return;
    voice->pan = std::clamp(pan, -1.0f, 1.0f);
    voice->retiring = false;
    voice->Fade(gain, fade_ms);
}

bool AdvhdAudioMixer::Playing(VoiceID id) const {
    const std::lock_guard lock(state_->mutex);
    const auto *voice = state_->Find(id);
    return voice && !voice->finished;
}

void AdvhdAudioMixer::SetPaused(bool paused) {
    {
        const std::lock_guard lock(state_->mutex);
        state_->paused = paused;
    }
    if (!paused) {
        for (auto &entry : state_->voices) state_->Fill(entry.second);
    }
}

void AdvhdAudioMixer::SetVoicePaused(VoiceID id, bool paused) {
    auto *voice = state_->Find(id);
    if (!voice) return;
    {
        const std::lock_guard lock(state_->mutex);
        voice->paused = paused;
    }
    if (!paused) state_->Fill(*voice);
}

void AdvhdAudioMixer::Tick(uint32_t elapsed_ms) {
    {
        const std::lock_guard lock(state_->mutex);
        if (state_->paused) return;
        for (auto it = state_->voices.begin(); it != state_->voices.end();) {
            auto &voice = it->second;
            if (!voice.finished && !voice.paused && voice.fade_elapsed < voice.fade_total) {
                voice.fade_elapsed += std::min(elapsed_ms, voice.fade_total - voice.fade_elapsed);
                const float ratio = static_cast<float>(voice.fade_elapsed) / voice.fade_total;
                voice.gain = voice.start_gain + (voice.target_gain - voice.start_gain) * ratio;
                if (voice.retiring && voice.fade_elapsed == voice.fade_total) voice.finished = true;
            }
            if (voice.finished) it = state_->voices.erase(it);
            else ++it;
        }
    }
    for (auto &entry : state_->voices) state_->Fill(entry.second);
}

bool AdvhdAudioMixer::Seek(VoiceID id, double seconds) {
    auto *voice = state_->Find(id);
    if (!voice || !std::isfinite(seconds) || seconds < 0) return false;
    const double duration = static_cast<double>(voice->Frames()) / kSampleRate;
    if (seconds >= duration) {
        if (!voice->loop) {
            Stop(id);
            return true;
        }
        seconds = std::fmod(seconds, duration);
    }
    std::unique_ptr<Tempo> replacement;
    if (voice->speed != 1.0) {
        replacement = Tempo::Create(voice->speed);
        if (!replacement) return false;
    }
    const auto frame = std::min(static_cast<size_t>(seconds * kSampleRate), voice->Frames() - 1);
    {
        const std::lock_guard lock(state_->mutex);
        if (replacement) replacement->SetPosition(frame, voice->Frames(), voice->loop, voice->speed);
        voice->tempo.swap(replacement);
        voice->cursor = frame;
        voice->finished = false;
    }
    state_->Fill(*voice);
    return true;
}

bool AdvhdAudioMixer::SetSpeed(VoiceID id, double speed) {
    auto *voice = state_->Find(id);
    if (!voice || !std::isfinite(speed) || speed < 0.25 || speed > 4) return false;
    if (voice->speed == speed) return true;
    std::unique_ptr<Tempo> replacement;
    if (speed != 1.0) {
        replacement = Tempo::Create(speed);
        if (!replacement) return false;
    }
    {
        const std::lock_guard lock(state_->mutex);
        if (replacement) replacement->SetPosition(static_cast<size_t>(voice->cursor), voice->Frames(), voice->loop, speed);
        voice->tempo.swap(replacement);
        voice->speed = speed;
    }
    state_->Fill(*voice);
    return true;
}

bool AdvhdAudioMixer::RenderOffline(uint32_t frames, float *left, float *right) {
    if (!state_->offline || !left || !right || !frames) return false;
    size_t rendered = 0;
    while (rendered < frames) {
        for (auto &entry : state_->voices) state_->Fill(entry.second);
        const auto count = std::min(kDeviceFrames, frames - rendered);
        state_->Render(count, left + rendered, right + rendered, 1);
        rendered += count;
    }
    return true;
}

} // namespace aether::native_host
