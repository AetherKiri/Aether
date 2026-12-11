#include "aether/native_host/movie_player.h"
#include "audio_clip.h"
#include "video_subtitles.h"

#include <AL/al.h>
#include <AL/alc.h>

#if defined(__EMSCRIPTEN__)
#include <emscripten.h>
#endif

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/channel_layout.h>
#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
#include <libavfilter/avfilter.h>
#include <libavfilter/buffersink.h>
#include <libavfilter/buffersrc.h>
#include <libavutil/opt.h>
#endif
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>
}

#include <algorithm>
#include <array>
#include <cerrno>
#include <cmath>
#include <deque>
#include <filesystem>
#include <optional>
#include <string>
#include <utility>
#include <vector>

namespace aether::native_host {
namespace {

constexpr int kAudioRate = 48000;
constexpr int kAudioChannels = 2;
constexpr int kAudioBlock = kAudioRate / 20;
constexpr AVRational kMilliseconds{1, 1000};

#if defined(__EMSCRIPTEN__)
// Emscripten's alcDestroyContext drops the OpenAL context and its scheduler.
// Close the Web Audio device it created while the context is still reachable.
EM_JS_DEPS(aether_movie_audio, "$AL");
EM_JS(void, CloseBrowserAudioContext, (ALCcontext * handle), {
    const contexts = AL.contexts;
    const audio = (contexts.get?.(handle) ?? contexts[handle])?.audioCtx;
    if (audio?.close && audio.state !== 'closed') audio.close().catch(() => {});
});
#endif

std::string AvError(int status) {
    std::array<char, AV_ERROR_MAX_STRING_SIZE> text{};
    av_strerror(status, text.data(), text.size());
    return text.data();
}

// Independent input cursors allow a small video look-ahead and an audio queue
// without accumulating packets when one track leads the other.
struct Decoder {
    AVFormatContext *input = nullptr;
    AVCodecContext *codec = nullptr;
    AVFrame *frame = av_frame_alloc();
    AVPacket *packet = av_packet_alloc();
    int track = -1;
    bool draining = false;

    ~Decoder() {
        av_packet_free(&packet);
        av_frame_free(&frame);
        avcodec_free_context(&codec);
        avformat_close_input(&input);
    }

    int Open(const char *path, AVMediaType type) {
        if (!frame || !packet) return AVERROR(ENOMEM);
        AVDictionary *options = nullptr;
        av_dict_set(&options, "protocol_whitelist", "file", 0);
        int result = avformat_open_input(&input, path, nullptr, &options);
        av_dict_free(&options);
        if (result < 0) return result;
        result = avformat_find_stream_info(input, nullptr);
        if (result < 0) return result;
        const AVCodec *decoder = nullptr;
        track = av_find_best_stream(input, type, -1, -1, &decoder, 0);
        if (track < 0) return track;
        codec = avcodec_alloc_context3(decoder);
        if (!codec) return AVERROR(ENOMEM);
        result = avcodec_parameters_to_context(codec, stream().codecpar);
        return result < 0 ? result : avcodec_open2(codec, decoder, nullptr);
    }

    const AVStream &stream() const { return *input->streams[track]; }

    bool Seekable() const {
        return input->pb && (input->pb->seekable & AVIO_SEEKABLE_NORMAL) != 0;
    }

    int Seek(int64_t timestamp) {
        const int result = av_seek_frame(input, track, timestamp, AVSEEK_FLAG_BACKWARD);
        if (result >= 0) {
            avcodec_flush_buffers(codec);
            av_packet_unref(packet);
            av_frame_unref(frame);
            draining = false;
        }
        return result;
    }

    int Read() {
        for (;;) {
            const int result = avcodec_receive_frame(codec, frame);
            if (result != AVERROR(EAGAIN)) return result;
            if (draining) return AVERROR_EOF;
            int next;
            do {
                av_packet_unref(packet);
                next = av_read_frame(input, packet);
            } while (next >= 0 && packet->stream_index != track);
            if (next < 0 && next != AVERROR_EOF) return next;
            draining = next == AVERROR_EOF;
            next = avcodec_send_packet(codec, draining ? nullptr : packet);
            av_packet_unref(packet);
            if (next < 0) return next;
        }
    }
};

class AudioContext {
public:
    explicit AudioContext(ALCcontext *context)
        : previous_(alcGetCurrentContext()), active_(alcMakeContextCurrent(context) == ALC_TRUE) {}
    ~AudioContext() { if (active_) alcMakeContextCurrent(previous_); }
    explicit operator bool() const { return active_; }
private:
    ALCcontext *previous_;
    bool active_;
};

#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
// OpenAL consumes the time-stretched PCM at its normal sample rate. The
// chunks handed to it retain their positions on the original media timeline.
constexpr int kTempoBlock = kAudioRate / 50;

struct AudioTempo {
    AVFilterGraph *graph = avfilter_graph_alloc();
    AVFilterContext *source = nullptr;
    AVFilterContext *sink = nullptr;
    AVFrame *input = av_frame_alloc();
    AVFrame *output = av_frame_alloc();
    int64_t input_pts = 0;
    int output_offset = 0;
    double rate;

    explicit AudioTempo(double value) : rate(value) {}
    ~AudioTempo() {
        av_frame_free(&input);
        av_frame_free(&output);
        avfilter_graph_free(&graph);
    }

    bool Open() {
        if (!graph || !input || !output) return false;
        graph->nb_threads = 1;
        const auto *abuffer = avfilter_get_by_name("abuffer");
        const auto *atempo = avfilter_get_by_name("atempo");
        const auto *abuffersink = avfilter_get_by_name("abuffersink");
        if (!abuffer || !atempo || !abuffersink) return false;
        auto *tempo = avfilter_graph_alloc_filter(graph, atempo, "tempo");
        return tempo &&
            av_opt_set_double(tempo, "tempo", rate, AV_OPT_SEARCH_CHILDREN) >= 0 &&
            avfilter_init_str(tempo, nullptr) >= 0 &&
            avfilter_graph_create_filter(&source, abuffer, "source",
                "sample_rate=48000:sample_fmt=s16:channel_layout=stereo:time_base=1/48000", nullptr, graph) >= 0 &&
            avfilter_graph_create_filter(&sink, abuffersink, "sink", nullptr, nullptr, graph) >= 0 &&
            avfilter_link(source, 0, tempo, 0) >= 0 &&
            avfilter_link(tempo, 0, sink, 0) >= 0 &&
            avfilter_graph_config(graph, nullptr) >= 0;
    }

    int Write(const std::vector<int16_t> &pcm) {
        av_frame_unref(input);
        input->format = AV_SAMPLE_FMT_S16;
        input->sample_rate = kAudioRate;
        input->nb_samples = static_cast<int>(pcm.size() / kAudioChannels);
        input->pts = input_pts;
        av_channel_layout_default(&input->ch_layout, kAudioChannels);
        const int result = av_frame_get_buffer(input, 0);
        if (result < 0) return result;
        std::copy(pcm.begin(), pcm.end(), reinterpret_cast<int16_t *>(input->data[0]));
        input_pts += input->nb_samples;
        return av_buffersrc_add_frame_flags(source, input, 0);
    }

    int Finish() { return av_buffersrc_close(source, input_pts, 0); }

    int Read(const int16_t *&samples) {
        if (output_offset >= output->nb_samples) {
            av_frame_unref(output);
            output_offset = 0;
            const int result = av_buffersink_get_frame(sink, output);
            if (result < 0) return result;
        }
        // atempo can return a frame much longer than an OpenAL buffer. Keep
        // its unqueued part here so existing sound cannot fill over a second
        // of output before applying the next selected rate.
        const int frames = std::min(kTempoBlock, output->nb_samples - output_offset);
        if (frames <= 0 || !output->data[0]) return AVERROR(EIO);
        samples = reinterpret_cast<const int16_t *>(output->data[0]) + output_offset * kAudioChannels;
        output_offset += frames;
        return frames;
    }
};
#endif

struct AudioOutput {
    struct Chunk {
        int frames;
        double begin;
        double end;
    };

    ALCdevice *device = nullptr;
    ALCcontext *context = nullptr;
    ALuint source = 0;
    std::array<ALuint, 6> buffers{};
    std::deque<ALuint> free_buffers;
    std::deque<Chunk> queued;
    int64_t clock_base_ms = 0;
    std::optional<int64_t> seek_target_ms;
    SwrContext *resampler = nullptr;
    bool ended = false;
    bool decoded_ended = false;
    std::vector<int16_t> pcm;
    int64_t decoded_samples = 0;
    double queued_through = 0;
    double played_through = 0;
#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
    std::unique_ptr<AudioTempo> tempo;
    std::unique_ptr<AudioTempo> pending_tempo;
    bool change_pending = false;
    bool tempo_flushing = false;
#endif

    ~AudioOutput() {
        if (context) {
            {
                AudioContext current(context);
                if (current) {
                    if (source) alDeleteSources(1, &source);
                    for (const ALuint buffer : buffers)
                        if (buffer) alDeleteBuffers(1, &buffer);
                }
            }
#if defined(__EMSCRIPTEN__)
            CloseBrowserAudioContext(context);
#endif
            alcDestroyContext(context);
        }
        if (device) alcCloseDevice(device);
        swr_free(&resampler);
    }

    bool Open() {
        device = alcOpenDevice(nullptr);
        if (!device) return false;
        context = alcCreateContext(device, nullptr);
        if (!context) return false;
        AudioContext current(context);
        if (!current) return false;
        alGenSources(1, &source);
        alGenBuffers(static_cast<ALsizei>(buffers.size()), buffers.data());
        free_buffers.assign(buffers.begin(), buffers.end());
        return alGetError() == AL_NO_ERROR;
    }

    static bool CanSetRate() {
#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
        return avfilter_get_by_name("atempo") && avfilter_get_by_name("abuffer") &&
            avfilter_get_by_name("abuffersink");
#else
        return false;
#endif
    }

    bool SetRate(double rate) {
#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
        std::unique_ptr<AudioTempo> next;
        if (rate != 1.0) {
            next = std::make_unique<AudioTempo>(rate);
            if (!next->Open()) return false;
        }
        pending_tempo = std::move(next);
        change_pending = true;
        return true;
#else
        return rate == 1.0;
#endif
    }

    bool Reset(int64_t position_ms, int64_t target_ms, double rate) {
        if (!SetRate(rate)) return false;
#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
        tempo = std::move(pending_tempo);
        change_pending = false;
        tempo_flushing = false;
#endif
        AudioContext current(context);
        if (!current) return false;
        alSourceStop(source);
        if (!queued.empty()) {
            std::array<ALuint, 6> discarded{};
            alSourceUnqueueBuffers(source, static_cast<ALsizei>(queued.size()), discarded.data());
        }
        free_buffers.assign(buffers.begin(), buffers.end());
        queued.clear();
        decoded_samples = 0;
        queued_through = 0;
        played_through = 0;
        clock_base_ms = position_ms;
        seek_target_ms = target_ms;
        ended = false;
        decoded_ended = false;
        pcm.clear();
        swr_free(&resampler);
        return alGetError() == AL_NO_ERROR;
    }

    int AppendAudio(AVFrame *frame) {
        if (!resampler) {
            AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
            const int result = swr_alloc_set_opts2(&resampler, &stereo, AV_SAMPLE_FMT_S16, kAudioRate,
                &frame->ch_layout, static_cast<AVSampleFormat>(frame->format), frame->sample_rate, 0, nullptr);
            if (result < 0) return result;
            const int started = swr_init(resampler);
            if (started < 0) return started;
        }
        const int capacity = swr_get_out_samples(resampler, frame ? frame->nb_samples : 0);
        if (capacity < 0) return capacity;
        const size_t offset = pcm.size();
        pcm.resize(offset + static_cast<size_t>(capacity) * kAudioChannels);
        uint8_t *destination = reinterpret_cast<uint8_t *>(pcm.data() + offset);
        const int samples = swr_convert(resampler, &destination, capacity,
            frame ? const_cast<const uint8_t **>(frame->extended_data) : nullptr,
            frame ? frame->nb_samples : 0);
        if (samples < 0) return samples;
        pcm.resize(offset + static_cast<size_t>(samples) * kAudioChannels);
        return samples;
    }

    int DecodePcm(Decoder &decoder, int frames_per_block = kAudioBlock) {
        pcm.clear();
        while (!decoded_ended && pcm.size() < static_cast<size_t>(frames_per_block) * kAudioChannels) {
            const int result = decoder.Read();
            if (result < 0 && result != AVERROR_EOF) return result;
            decoded_ended = result == AVERROR_EOF;
            if (decoded_ended && !resampler) break;
            int64_t trim_ms = 0;
            if (!decoded_ended && seek_target_ms) {
                const auto *frame = decoder.frame;
                const auto timestamp = frame->best_effort_timestamp;
                if (timestamp != AV_NOPTS_VALUE && frame->sample_rate > 0) {
                    const auto start = av_rescale_q(timestamp, decoder.stream().time_base, kMilliseconds);
                    const auto duration = av_rescale_q(frame->nb_samples, {1, frame->sample_rate}, kMilliseconds);
                    if (start + duration <= *seek_target_ms) continue;
                    trim_ms = std::max<int64_t>(0, *seek_target_ms - start);
                }
                seek_target_ms.reset();
            }
            const auto offset = pcm.size();
            const int converted = AppendAudio(decoded_ended ? nullptr : decoder.frame);
            if (converted < 0) return converted;
            if (trim_ms > 0) {
                const auto discard = std::min<int64_t>(converted, trim_ms * kAudioRate / 1000);
                pcm.erase(pcm.begin() + offset, pcm.begin() + offset + discard * kAudioChannels);
            }
        }
        const auto frames = static_cast<int>(pcm.size() / kAudioChannels);
        decoded_samples += frames;
        return frames;
    }

    int ReadOutput(Decoder &decoder, const int16_t *&samples, double &media_end) {
#if defined(AETHER_NATIVE_HOST_MOVIE_TEMPO)
        while (tempo || change_pending) {
            if (!tempo) {
                tempo = std::move(pending_tempo);
                change_pending = false;
                continue;
            }
            // Drain existing sound at its old tempo. This also works for
            // inputs that cannot seek, and does not discard queued audio.
            if ((change_pending || decoded_ended) && !tempo_flushing) {
                const int result = tempo->Finish();
                if (result < 0) return result;
                tempo_flushing = true;
            }
            const int frames = tempo->Read(samples);
            if (frames > 0) {
                media_end = std::min<double>(decoded_samples, queued_through + frames * tempo->rate);
                return frames;
            }
            if (frames == AVERROR_EOF) {
                // The filter can round its tail. Start the next segment at
                // the exact number of original samples supplied to it.
                queued_through = static_cast<double>(decoded_samples);
                tempo.reset();
                tempo_flushing = false;
                continue;
            }
            if (frames != AVERROR(EAGAIN)) return frames < 0 ? frames : AVERROR(EIO);
            if (tempo_flushing) return AVERROR(EIO);
            const int decoded = DecodePcm(decoder, kTempoBlock);
            if (decoded < 0) return decoded;
            if (decoded > 0) {
                const int result = tempo->Write(pcm);
                if (result < 0) return result;
            }
        }
#endif
        const int frames = DecodePcm(decoder);
        samples = pcm.data();
        media_end = static_cast<double>(decoded_samples);
        return frames;
    }

    int Fill(Decoder &decoder) {
        ALint processed = 0;
        alGetSourcei(source, AL_BUFFERS_PROCESSED, &processed);
        while (processed-- > 0) {
            ALuint buffer = 0;
            alSourceUnqueueBuffers(source, 1, &buffer);
            free_buffers.push_back(buffer);
            played_through = queued.front().end;
            queued.pop_front();
        }
        while (!ended && !free_buffers.empty()) {
            const int16_t *samples = nullptr;
            double media_end = 0;
            const int frames = ReadOutput(decoder, samples, media_end);
            if (frames < 0) return frames;
            if (frames == 0) {
                ended = true;
                break;
            }
            const auto buffer = free_buffers.front();
            free_buffers.pop_front();
            alBufferData(buffer, AL_FORMAT_STEREO16, samples,
                         static_cast<ALsizei>(frames * kAudioChannels * sizeof(int16_t)), kAudioRate);
            alSourceQueueBuffers(source, 1, &buffer);
            queued.push_back({frames, queued_through, media_end});
            queued_through = media_end;
        }
        ALint playback = 0;
        alGetSourcei(source, AL_SOURCE_STATE, &playback);
        if (!queued.empty() && playback != AL_PLAYING) alSourcePlay(source);
        return alGetError() == AL_NO_ERROR ? 0 : AVERROR(EIO);
    }

    int64_t PositionMs() const {
        ALint offset = 0;
        if (!queued.empty()) alGetSourcei(source, AL_SAMPLE_OFFSET, &offset);
        double position = ended && queued.empty() ? decoded_samples : played_through;
        for (const auto &chunk : queued) {
            if (offset < chunk.frames) {
                position = chunk.begin + (chunk.end - chunk.begin) * offset / chunk.frames;
                break;
            }
            offset -= chunk.frames;
            position = chunk.end;
        }
        return clock_base_ms + static_cast<int64_t>(position * 1000 / kAudioRate);
    }
};

} // namespace

#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE) || defined(AETHER_NATIVE_HOST_WITH_YURIS) || \
    defined(AETHER_NATIVE_HOST_WITH_PORTABLE_ADVHD_AUDIO)
static std::optional<PcmAudioClip> DecodeAudioClipAtRate(const char *path, int sample_rate) {
    constexpr size_t max_samples = 64 * 1024 * 1024;
    Decoder decoder;
    if (decoder.Open(path, AVMEDIA_TYPE_AUDIO) < 0) return {};
    PcmAudioClip clip;
    const auto source_rate = decoder.codec->sample_rate;
    if (source_rate <= 0 || sample_rate < 0) return {};
    clip.sample_rate = sample_rate ? sample_rate : source_rate;
    AVChannelLayout stereo = AV_CHANNEL_LAYOUT_STEREO;
    SwrContext *context = nullptr;
    const int setup = swr_alloc_set_opts2(&context, &stereo, AV_SAMPLE_FMT_S16, clip.sample_rate,
        &decoder.codec->ch_layout, decoder.codec->sample_fmt, source_rate, 0, nullptr);
    const std::unique_ptr<SwrContext, void (*)(SwrContext *)> resampler(context,
        [](SwrContext *value) { swr_free(&value); });
    if (setup < 0 || !resampler || swr_init(resampler.get()) < 0) return {};

    for (;;) {
        const int status = decoder.Read();
        if (status < 0 && status != AVERROR_EOF) return {};
        const bool done = status == AVERROR_EOF;
        const int frames = done ? 0 : decoder.frame->nb_samples;
        const int capacity = swr_get_out_samples(resampler.get(), frames);
        if (capacity < 0 || static_cast<size_t>(capacity) > (max_samples - clip.samples.size()) / 2) {
            return {};
        }
        const auto offset = clip.samples.size();
        clip.samples.resize(offset + static_cast<size_t>(capacity) * 2);
        if (capacity != 0) {
            auto *dest = reinterpret_cast<uint8_t *>(clip.samples.data() + offset);
            const auto *source = done ? nullptr : decoder.frame->extended_data;
            const int received = swr_convert(resampler.get(), &dest, capacity,
                const_cast<const uint8_t **>(source), frames);
            if (received < 0) return {};
            clip.samples.resize(offset + static_cast<size_t>(received) * 2);
        }
        if (done) break;
        av_frame_unref(decoder.frame);
    }
    if (clip.samples.empty()) return {};
    return clip;
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE) || defined(AETHER_NATIVE_HOST_WITH_YURIS)
std::optional<PcmAudioClip> DecodeAudioClip(const char *path) {
    return DecodeAudioClipAtRate(path, 0);
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_PORTABLE_ADVHD_AUDIO)
std::optional<PcmAudioClip> DecodeAudioClip(const char *path, int sample_rate) {
    return DecodeAudioClipAtRate(path, sample_rate);
}
#endif

struct MoviePlayer::Playback {
    Decoder video;
    std::unique_ptr<Decoder> audio;
    std::unique_ptr<AudioOutput> output;
    SwsContext *scale = nullptr;
    State state = State::Playing;
    std::string failure;
    std::vector<uint8_t> rgba;
    engine_frame_desc_t description{};
    bool paused = false;
    bool video_ended = false;
    bool video_pending = false;
    int64_t video_origin = AV_NOPTS_VALUE;
    int64_t video_pts = 0;
    int64_t video_end = 0;
    int64_t regular_frame_ms = 40;
    int64_t position_ms = 0;
    int64_t duration_ms = 0;
    double rate = 1.0;
    double clock_fraction_ms = 0;

    ~Playback() { sws_freeContext(scale); }

    bool Fail(std::string message) {
        failure = std::move(message);
        state = State::Error;
        return false;
    }

    bool ReadVideo() {
        const int result = video.Read();
        video_ended = result == AVERROR_EOF;
        if (video_ended) return true;
        if (result < 0) return Fail(AvError(result));
        video_pending = true;
        const int64_t timestamp = video.frame->best_effort_timestamp;
        if (timestamp != AV_NOPTS_VALUE && video_origin == AV_NOPTS_VALUE) video_origin = timestamp;
        video_pts = timestamp == AV_NOPTS_VALUE ? video_end
            : std::max<int64_t>(0, av_rescale_q(timestamp - video_origin, video.stream().time_base, kMilliseconds));
        const int64_t duration = video.frame->duration > 0
            ? av_rescale_q(video.frame->duration, video.stream().time_base, kMilliseconds) : regular_frame_ms;
        video_end = video_pts + std::max<int64_t>(1, duration);
        return true;
    }

    bool Publish() {
        const auto &frame = *video.frame;
        const int width = frame.width;
        const int height = frame.height;
        if (width <= 0 || height <= 0 || width > 8192 || height > 8192) return Fail("Invalid movie dimensions.");
        scale = sws_getCachedContext(scale, width, height, static_cast<AVPixelFormat>(frame.format),
                                    width, height, AV_PIX_FMT_RGBA, SWS_BILINEAR, nullptr, nullptr, nullptr);
        if (!scale) return Fail("Could not convert a movie frame.");
        const int stride = width * 4;
        rgba.resize(static_cast<size_t>(stride) * height + AV_INPUT_BUFFER_PADDING_SIZE);
        uint8_t *planes[] = {rgba.data(), nullptr, nullptr, nullptr};
        const int strides[] = {stride, 0, 0, 0};
        if (sws_scale(scale, frame.data, frame.linesize, 0, height, planes, strides) != height)
            return Fail("Could not read a complete movie frame.");
        description.struct_size = sizeof(description);
        description.width = width;
        description.height = height;
        description.stride_bytes = stride;
        description.pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
        ++description.frame_serial;
        video_pending = false;
        return true;
    }
};

MoviePlayer::MoviePlayer() = default;
MoviePlayer::~MoviePlayer() = default;

bool MoviePlayer::Open(const char *path) {
    Close();
    playback_ = std::make_unique<Playback>();
    auto &playback = *playback_;
    std::error_code error;
    if (!path || !std::filesystem::is_regular_file(std::filesystem::u8path(path), error))
        return playback.Fail("Choose a readable movie file.");
    const int result = playback.video.Open(path, AVMEDIA_TYPE_VIDEO);
    if (result < 0) return playback.Fail(AvError(result));
    const auto duration = playback.video.input->duration;
    if (duration > 0) {
        playback.duration_ms = av_rescale_q(duration, AV_TIME_BASE_Q, kMilliseconds);
    }
    const auto rate = av_guess_frame_rate(playback.video.input,
        playback.video.input->streams[playback.video.track], nullptr);
    if (rate.num > 0 && rate.den > 0)
        playback.regular_frame_ms = std::max<int64_t>(1, av_rescale_q(1, av_inv_q(rate), kMilliseconds));
    if (!playback.ReadVideo()) return false;
    if (playback.video_ended) return playback.Fail("The movie contains no video frames.");
    if (!playback.Publish()) return false;

    if (av_find_best_stream(playback.video.input, AVMEDIA_TYPE_AUDIO, -1, -1, nullptr, 0) >= 0) {
        playback.audio = std::make_unique<Decoder>();
        const int audio_result = playback.audio->Open(path, AVMEDIA_TYPE_AUDIO);
        if (audio_result < 0) return playback.Fail(AvError(audio_result));
        playback.output = std::make_unique<AudioOutput>();
        if (!playback.output->Open()) return playback.Fail("Could not open movie audio output.");
    }
    return true;
}

void MoviePlayer::Close() {
    if (playback_) frame_base_ += playback_->description.frame_serial;
    playback_.reset();
}

void MoviePlayer::SetPaused(bool paused) {
    if (!playback_ || playback_->state != State::Playing || playback_->paused == paused) return;
    playback_->paused = paused;
    if (paused && playback_->output) {
        auto &output = *playback_->output;
        AudioContext current(output.context);
        if (current) alSourcePause(output.source);
    }
}

bool MoviePlayer::SetVolume(double volume) {
    if (!playback_ || !std::isfinite(volume)) return false;
    if (auto &output = playback_->output) {
        AudioContext current(output->context);
        if (!current) return false;
        alSourcef(output->source, AL_GAIN, static_cast<float>(std::clamp(volume, 0.0, 1.0)));
    }
    return true;
}

bool MoviePlayer::SetRate(double rate) {
    if (!playback_ || playback_->state == State::Error ||
        !std::isfinite(rate) || rate < 0.5 || rate > 2.0) return false;
    if (playback_->rate == rate) return true;
    if (auto &output = playback_->output) {
        if (!output->SetRate(rate)) return false;
    }
    playback_->rate = rate;
    return true;
}

double MoviePlayer::Rate() const {
    if (!playback_ || playback_->state == State::Error ||
        (playback_->output && !AudioOutput::CanSetRate())) return 0.0;
    return playback_->rate;
}

bool MoviePlayer::Seek(int64_t position_ms) {
    if (!Seekable()) return false;
    auto &playback = *playback_;
    const auto position = std::clamp<int64_t>(position_ms, 0, playback.duration_ms);
    const auto video_base = playback.video.stream().time_base;
    const auto seek_position = std::min(position, playback.duration_ms - 1);
    const auto video_timestamp = playback.video_origin +
        av_rescale_q_rnd(seek_position, kMilliseconds, video_base, AV_ROUND_DOWN);
    const int result = playback.video.Seek(video_timestamp);
    if (result < 0) return playback.Fail(AvError(result));
    if (playback.audio) {
        const auto target = av_rescale_q(playback.video_origin, video_base, kMilliseconds) + position;
        const auto audio_timestamp = av_rescale_q_rnd(
            target, kMilliseconds, playback.audio->stream().time_base, AV_ROUND_DOWN);
        const int audio_result = playback.audio->Seek(audio_timestamp);
        if (audio_result < 0) return playback.Fail(AvError(audio_result));
        if (!playback.output->Reset(position, target, playback.rate)) return playback.Fail("Could not seek movie audio.");
    }
    playback.state = State::Playing;
    playback.position_ms = position;
    playback.clock_fraction_ms = 0;
    playback.video_ended = false;
    playback.video_pending = false;
    playback.video_end = 0;

    // Decode the closest frame at or before the requested time. Preserve the
    // first later frame for Tick and supply a frame even for a stream gap.
    bool published = false;
    while (!playback.video_ended) {
        if (!playback.ReadVideo()) return false;
        if (playback.video_ended || (published && playback.video_pts > position)) break;
        if (!playback.Publish()) return false;
        published = true;
    }
    return true;
}

MoviePlayer::State MoviePlayer::Tick(uint32_t elapsed_ms) {
    if (!playback_) return State::Idle;
    auto &playback = *playback_;
    if (playback.state != State::Playing || playback.paused) return playback.state;
    bool audio_done = true;
    if (playback.output) {
        auto &output = *playback.output;
        AudioContext current(output.context);
        if (!current) {
            playback.Fail("Could not activate movie audio output.");
            return playback.state;
        }
        const int result = output.Fill(*playback.audio);
        if (result < 0) {
            playback.Fail(AvError(result));
            return playback.state;
        }
        audio_done = output.ended && output.queued.empty();
        playback.position_ms = std::max(playback.position_ms, output.PositionMs());
    }
    if (audio_done) {
        const double elapsed = elapsed_ms * playback.rate + playback.clock_fraction_ms;
        const auto milliseconds = static_cast<int64_t>(elapsed);
        playback.position_ms += milliseconds;
        playback.clock_fraction_ms = elapsed - milliseconds;
    }

    for (int count = 0; count < 128 && !playback.video_ended; ++count) {
        if (!playback.video_pending && !playback.ReadVideo()) return playback.state;
        if (playback.video_ended || playback.video_pts > playback.position_ms) break;
        if (!playback.Publish()) return playback.state;
    }
    if (playback.video_ended && audio_done && playback.position_ms >= playback.video_end)
        playback.state = State::Ended;
    return playback.state;
}

MoviePlayer::State MoviePlayer::status() const { return playback_ ? playback_->state : State::Idle; }
void MoviePlayer::LoadSubtitleTracks(VideoSubtitles &subtitles, const char *path) const {
    if (!playback_ || playback_->state == State::Error) return;
    const auto &playback = *playback_;
    const auto origin_ms = playback.video_origin == AV_NOPTS_VALUE ? 0
        : av_rescale_q(playback.video_origin, playback.video.stream().time_base, kMilliseconds);
    subtitles.Open(path, *playback.video.input, origin_ms);
}

int64_t MoviePlayer::PositionMs() const {
    if (!playback_) return 0;
    return playback_->duration_ms > 0 ? std::min(playback_->duration_ms, playback_->position_ms)
                                     : playback_->position_ms;
}
int64_t MoviePlayer::DurationMs() const { return playback_ ? playback_->duration_ms : 0; }
bool MoviePlayer::Seekable() const {
    return playback_ && playback_->state != State::Error && playback_->duration_ms > 0 &&
        playback_->video_origin != AV_NOPTS_VALUE && playback_->video.Seekable() &&
        (!playback_->audio || playback_->audio->Seekable());
}
bool MoviePlayer::Paused() const { return playback_ && playback_->paused; }
bool MoviePlayer::HasAudio() const { return playback_ && playback_->audio; }
std::string_view MoviePlayer::error() const { return playback_ ? std::string_view(playback_->failure) : std::string_view{}; }

const uint8_t *MoviePlayer::Frame(engine_frame_desc_t &description) const {
    if (!playback_ || playback_->state == State::Error || playback_->rgba.empty()) return nullptr;
    description = playback_->description;
    description.frame_serial += frame_base_;
    return playback_->rgba.data();
}

} // namespace aether::native_host
