#include "advhd_audio_mixer.h"

#import <AVFAudio/AVFAudio.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libswresample/swresample.h>
}

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <unordered_map>
#include <vector>

namespace aether::native_host {
namespace {

constexpr int kSampleRate = 48000;
constexpr AVAudioFrameCount kOfflineFrames = 4096;
constexpr size_t kVoiceCapacity = 1024;

template <typename T, void (*Free)(T **)>
struct AvDeleter {
    void operator()(T *context) const { Free(&context); }
};

class AudioDecoder {
public:
    AVAudioPCMBuffer *Decode(const char *path, AVAudioFormat *format) {
        AVFormatContext *input = nullptr;
        if (avformat_open_input(&input, path, nullptr, nullptr) < 0) return nil;
        std::unique_ptr<AVFormatContext, AvDeleter<AVFormatContext, avformat_close_input>> demux(input);
        if (avformat_find_stream_info(input, nullptr) < 0) return nil;
        const AVCodec *decoder = nullptr;
        const int stream = av_find_best_stream(input, AVMEDIA_TYPE_AUDIO, -1, -1, &decoder, 0);
        if (stream < 0 || !decoder) return nil;
        std::unique_ptr<AVCodecContext, AvDeleter<AVCodecContext, avcodec_free_context>> codec(avcodec_alloc_context3(decoder));
        if (!codec || avcodec_parameters_to_context(codec.get(), input->streams[stream]->codecpar) < 0 ||
            avcodec_open2(codec.get(), decoder, nullptr) < 0) return nil;
        std::unique_ptr<AVPacket, AvDeleter<AVPacket, av_packet_free>> packet(av_packet_alloc());
        std::unique_ptr<AVFrame, AvDeleter<AVFrame, av_frame_free>> frame(av_frame_alloc());
        if (!packet || !frame) return nil;
        int demuxed;
        while ((demuxed = av_read_frame(input, packet.get())) >= 0) {
            const bool decoded = packet->stream_index != stream ||
                (avcodec_send_packet(codec.get(), packet.get()) >= 0 && Receive(codec.get(), frame.get()));
            av_packet_unref(packet.get());
            if (!decoded) return nil;
        }
        if (demuxed != AVERROR_EOF || avcodec_send_packet(codec.get(), nullptr) < 0 ||
            !Receive(codec.get(), frame.get()) || !resample_ || !Append(nullptr, 0) || pcm_[0].empty()) return nil;

        const auto length = static_cast<AVAudioFrameCount>(pcm_[0].size());
        auto *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:length];
        if (!buffer) return nil;
        buffer.frameLength = length;
        for (size_t channel = 0; channel < pcm_.size(); ++channel) {
            std::memcpy(buffer.floatChannelData[channel], pcm_[channel].data(), length * sizeof(float));
        }
        return buffer;
    }

private:
    bool Receive(AVCodecContext *codec, AVFrame *frame) {
        int result;
        while ((result = avcodec_receive_frame(codec, frame)) >= 0) {
            if (!resample_ && !InitializeResampler(*frame)) return false;
            const bool converted = Append(const_cast<const uint8_t **>(frame->extended_data), frame->nb_samples);
            av_frame_unref(frame);
            if (!converted) return false;
        }
        return result == AVERROR(EAGAIN) || result == AVERROR_EOF;
    }

    bool InitializeResampler(const AVFrame &frame) {
        AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
        SwrContext *context = nullptr;
        const auto result = swr_alloc_set_opts2(&context, &stereo, AV_SAMPLE_FMT_FLTP, kSampleRate,
            &frame.ch_layout, static_cast<AVSampleFormat>(frame.format), frame.sample_rate, 0, nullptr);
        resample_.reset(context);
        return result >= 0 && context && swr_init(context) >= 0;
    }

    bool Append(const uint8_t **input, int input_frames) {
        const auto available = swr_get_out_samples(resample_.get(), input_frames);
        const auto previous = pcm_[0].size();
        if (available < 0 || static_cast<size_t>(available) > std::numeric_limits<AVAudioFrameCount>::max() - previous) {
            return false;
        }
        std::array<uint8_t *, 2> output;
        for (size_t channel = 0; channel < pcm_.size(); ++channel) {
            pcm_[channel].resize(previous + available);
            output[channel] = reinterpret_cast<uint8_t *>(pcm_[channel].data() + previous);
        }
        const auto produced = swr_convert(resample_.get(), output.data(), available, input, input_frames);
        if (produced < 0) return false;
        for (auto &channel : pcm_) channel.resize(previous + produced);
        return true;
    }

    std::unique_ptr<SwrContext, AvDeleter<SwrContext, swr_free>> resample_;
    std::array<std::vector<float>, 2> pcm_;
};

AVAudioPCMBuffer *Tail(AVAudioPCMBuffer *clip, AVAudioFrameCount offset) {
    const auto frames = clip.frameLength - offset;
    auto *tail = [[AVAudioPCMBuffer alloc] initWithPCMFormat:clip.format frameCapacity:frames];
    if (!tail) return nil;
    tail.frameLength = frames;
    for (AVAudioChannelCount channel = 0; channel < clip.format.channelCount; ++channel) {
        std::memcpy(tail.floatChannelData[channel], clip.floatChannelData[channel] + offset, frames * sizeof(float));
    }
    return tail;
}

} // namespace

struct AdvhdAudioMixer::State {
    explicit State(bool render_offline) : offline(render_offline) {}

    struct Voice {
        AVAudioPlayerNode *player = nil;
        AVAudioUnitTimePitch *pitch = nil;
        AVAudioMixerNode *mixer = nil;
        AVAudioPCMBuffer *clip = nil;
        std::shared_ptr<std::atomic_bool> finished;
        bool loop = false;
        bool paused = false;
        bool retiring = false;
        float start_gain = 0;
        float target_gain = 0;
        uint32_t fade_total = 0;
        uint32_t fade_elapsed = 0;
    };

    bool Open() {
        if (engine) return true;
        auto *audio = [[AVAudioEngine alloc] init];
        format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:kSampleRate channels:2];
        if (!audio || !format) return false;
        if (offline && ![audio enableManualRenderingMode:AVAudioEngineManualRenderingModeOffline
            format:format maximumFrameCount:kOfflineFrames error:nil]) return false;
        engine = audio;
        return true;
    }

    bool Schedule(Voice &voice, AVAudioFrameCount offset) {
        auto *buffer = offset ? Tail(voice.clip, offset) : voice.clip;
        if (!buffer) return false;
        const auto finished = std::make_shared<std::atomic_bool>(false);
        voice.finished = finished;
        [voice.player stop];
        [voice.pitch reset];
        if (voice.loop) {
            if (offset) [voice.player scheduleBuffer:buffer completionHandler:nil];
            [voice.player scheduleBuffer:voice.clip atTime:nil options:AVAudioPlayerNodeBufferLoops completionHandler:nil];
        } else {
            [voice.player scheduleBuffer:buffer completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack
                       completionHandler:^(AVAudioPlayerNodeCompletionCallbackType) { finished->store(true); }];
        }
        if (!paused && !voice.paused) [voice.player play];
        return true;
    }

    Voice *Find(VoiceID id) {
        const auto found = voices.find(id);
        return found != voices.end() ? &found->second : nullptr;
    }

    void Remove(VoiceID id) {
        const auto found = voices.find(id);
        if (found == voices.end()) return;
        auto &voice = found->second;
        [voice.player stop];
        [engine detachNode:voice.player];
        [engine detachNode:voice.pitch];
        [engine detachNode:voice.mixer];
        voices.erase(found);
    }

    void Fade(Voice &voice, float gain, uint32_t duration) {
        voice.start_gain = voice.mixer.volume;
        voice.target_gain = std::clamp(gain, 0.0f, 1.0f);
        voice.fade_total = duration;
        voice.fade_elapsed = 0;
        if (!duration) voice.mixer.volume = voice.target_gain;
    }

    void PauseVoice(Voice &voice) {
        if (voice.finished->load()) return;
        if (paused || voice.paused) [voice.player pause];
        else if (!voice.player.playing) [voice.player play];
    }

    AVAudioEngine *engine = nil;
    AVAudioFormat *format = nil;
    std::unordered_map<VoiceID, Voice> voices;
    VoiceID next_id = 0;
    bool paused = false;
    bool offline;
};

AdvhdAudioMixer::AdvhdAudioMixer(bool offline) : state_(std::make_unique<State>(offline)) {}

AdvhdAudioMixer::~AdvhdAudioMixer() {
    @autoreleasepool {
        [state_->engine stop];
        while (!state_->voices.empty()) state_->Remove(state_->voices.begin()->first);
    }
}

AdvhdAudioMixer::VoiceID AdvhdAudioMixer::Play(const char *path, bool loop, float gain, float pan, uint32_t fade_ms) {
    @autoreleasepool {
        if (!path || !*path || state_->voices.size() >= kVoiceCapacity || !state_->Open()) return 0;
        AVAudioPCMBuffer *clip = nil;
        try {
            clip = AudioDecoder().Decode(path, state_->format);
        } catch (const std::bad_alloc &) {
            return 0;
        }
        if (!clip) return 0;
        const auto id = ++state_->next_id;
        auto &voice = state_->voices[id];
        voice.clip = clip;
        voice.loop = loop;
        voice.player = [[AVAudioPlayerNode alloc] init];
        voice.pitch = [[AVAudioUnitTimePitch alloc] init];
        voice.mixer = [[AVAudioMixerNode alloc] init];
        [state_->engine attachNode:voice.player];
        [state_->engine attachNode:voice.pitch];
        [state_->engine attachNode:voice.mixer];
        [state_->engine connect:voice.player to:voice.pitch format:state_->format];
        [state_->engine connect:voice.pitch to:voice.mixer format:state_->format];
        [state_->engine connect:voice.mixer to:state_->engine.mainMixerNode format:state_->format];
        voice.mixer.pan = std::clamp(pan, -1.0f, 1.0f);
        voice.mixer.volume = 0;
        state_->Fade(voice, gain, fade_ms);
        if ((!state_->engine.running && ![state_->engine startAndReturnError:nil]) || !state_->Schedule(voice, 0)) {
            state_->Remove(id);
            return 0;
        }
        return id;
    }
}

void AdvhdAudioMixer::Stop(VoiceID id, uint32_t fade_ms) {
    @autoreleasepool {
        auto *voice = state_->Find(id);
        if (!voice) return;
        if (!fade_ms || voice->paused || voice->finished->load()) state_->Remove(id);
        else {
            voice->retiring = true;
            state_->Fade(*voice, 0, fade_ms);
        }
    }
}

void AdvhdAudioMixer::SetLevel(VoiceID id, float gain, float pan, uint32_t fade_ms) {
    auto *voice = state_->Find(id);
    if (!voice) return;
    voice->mixer.pan = std::clamp(pan, -1.0f, 1.0f);
    voice->retiring = false;
    state_->Fade(*voice, gain, fade_ms);
}

bool AdvhdAudioMixer::Playing(VoiceID id) const {
    const auto *voice = state_->Find(id);
    return voice && !voice->finished->load();
}

void AdvhdAudioMixer::SetPaused(bool paused) {
    state_->paused = paused;
    for (auto &entry : state_->voices) state_->PauseVoice(entry.second);
}

void AdvhdAudioMixer::SetVoicePaused(VoiceID id, bool paused) {
    auto *voice = state_->Find(id);
    if (!voice) return;
    voice->paused = paused;
    state_->PauseVoice(*voice);
}

void AdvhdAudioMixer::Tick(uint32_t elapsed_ms) {
    @autoreleasepool {
        if (state_->paused) return;
        for (auto it = state_->voices.begin(); it != state_->voices.end();) {
            const auto id = it->first;
            auto &voice = it->second;
            ++it;
            if (voice.finished->load()) {
                state_->Remove(id);
            } else if (!voice.paused && voice.fade_elapsed != voice.fade_total) {
                voice.fade_elapsed += std::min(elapsed_ms, voice.fade_total - voice.fade_elapsed);
                const float ratio = static_cast<float>(voice.fade_elapsed) / voice.fade_total;
                voice.mixer.volume = voice.start_gain + (voice.target_gain - voice.start_gain) * ratio;
                if (voice.retiring && voice.fade_elapsed == voice.fade_total) state_->Remove(id);
            }
        }
    }
}

bool AdvhdAudioMixer::Seek(VoiceID id, double seconds) {
    @autoreleasepool {
        auto *voice = state_->Find(id);
        if (!voice || !std::isfinite(seconds) || seconds < 0) return false;
        const double duration = static_cast<double>(voice->clip.frameLength) / kSampleRate;
        if (seconds >= duration) {
            if (!voice->loop) {
                state_->Remove(id);
                return true;
            }
            seconds = std::fmod(seconds, duration);
        }
        return state_->Schedule(*voice, std::min(static_cast<AVAudioFrameCount>(seconds * kSampleRate),
                                                voice->clip.frameLength - 1));
    }
}

bool AdvhdAudioMixer::SetSpeed(VoiceID id, double speed) {
    auto *voice = state_->Find(id);
    if (!voice || !std::isfinite(speed) || speed < 0.25 || speed > 4) return false;
    voice->pitch.rate = static_cast<float>(speed);
    return true;
}

bool AdvhdAudioMixer::RenderOffline(uint32_t frames, float *left, float *right) {
    @autoreleasepool {
        if (!state_->offline || !state_->engine.running || !left || !right || !frames || frames > kOfflineFrames) return false;
        auto *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:state_->format frameCapacity:frames];
        if (!buffer || [state_->engine renderOffline:frames toBuffer:buffer error:nil] != AVAudioEngineManualRenderingStatusSuccess ||
            buffer.frameLength != frames) return false;
        std::memcpy(left, buffer.floatChannelData[0], frames * sizeof(float));
        std::memcpy(right, buffer.floatChannelData[1], frames * sizeof(float));
        return true;
    }
}

} // namespace aether::native_host
