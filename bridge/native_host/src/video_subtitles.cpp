#include "video_subtitles.h"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/common.h>
}

#include <algorithm>
#include <atomic>
#include <cctype>
#include <filesystem>
#include <mutex>
#include <optional>
#include <string_view>
#include <thread>
#include <utility>

#include <nlohmann/json.hpp>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;

constexpr AVRational kMilliseconds{1, 1000};

bool IsTextSubtitle(AVCodecID codec)
{
    switch (codec) {
    case AV_CODEC_ID_ASS:
    case AV_CODEC_ID_SSA:
    case AV_CODEC_ID_SUBRIP:
    case AV_CODEC_ID_WEBVTT:
    case AV_CODEC_ID_TEXT:
    case AV_CODEC_ID_MOV_TEXT:
        return avcodec_find_decoder(codec) != nullptr;
    default:
        return false;
    }
}

std::string_view Trim(std::string_view text)
{
    const auto first = text.find_first_not_of(" \t\r\n");
    if (first == text.npos) return {};
    return text.substr(first, text.find_last_not_of(" \t\r\n") - first + 1);
}

std::string TrackName(const AVStream &stream)
{
    for (const auto *key : {"title", "language"}) {
        const auto *entry = av_dict_get(stream.metadata, key, nullptr, 0);
        if (entry && !Trim(entry->value).empty()) return std::string(Trim(entry->value));
    }
    std::string codec = avcodec_get_name(stream.codecpar->codec_id);
    for (auto &character : codec) character = static_cast<char>(std::toupper(static_cast<unsigned char>(character)));
    return codec;
}

std::string CleanText(const AVSubtitleRect &rect)
{
    if (rect.text) return std::string(Trim(rect.text));
    if (!rect.ass) return {};
    std::string_view text(rect.ass);
    // FFmpeg returns the ASS packet event fields before the dialogue text.
    for (int field = 0; field < 8; ++field) {
        const size_t comma = text.find(',');
        if (comma == text.npos) return {};
        text.remove_prefix(comma + 1);
    }
    std::string output;
    while (!text.empty()) {
        const char character = text.front();
        text.remove_prefix(1);
        if (character == '{') {
            const auto end = text.find('}');
            if (end != text.npos) {
                text.remove_prefix(end + 1);
                continue;
            }
        }
        if (character == '\\' && !text.empty()) {
            const char code = text.front();
            if (code == 'N' || code == 'n' || code == 'h' || code == '{' || code == '}') {
                output += code == 'h' ? ' ' : code == '{' || code == '}' ? code : '\n';
                text.remove_prefix(1);
                continue;
            }
        }
        output += character;
    }
    return std::string(Trim(output));
}

struct Cue {
    int64_t start = 0;
    int64_t end = 0;
    int64_t max_end = 0;
    std::string text;
};

struct Decoder {
    AVFormatContext *input = avformat_alloc_context();
    AVCodecContext *codec = nullptr;
    AVPacket *packet = av_packet_alloc();
    int stream = -1;

    ~Decoder()
    {
        av_packet_free(&packet);
        avcodec_free_context(&codec);
        avformat_close_input(&input);
    }

    bool Open(const std::string &path, int embedded_stream, std::atomic<bool> &stop)
    {
        if (!input || !packet) return false;
        input->interrupt_callback = {
            [](void *context) -> int { return static_cast<std::atomic<bool> *>(context)->load(std::memory_order_relaxed); },
            &stop
        };
        AVDictionary *options = nullptr;
        av_dict_set(&options, "protocol_whitelist", "file", 0);
        const int opened = avformat_open_input(&input, path.c_str(), nullptr, &options);
        av_dict_free(&options);
        if (opened < 0) return false;

        stream = embedded_stream >= 0 ? embedded_stream : av_find_best_stream(input, AVMEDIA_TYPE_SUBTITLE, -1, -1, nullptr, 0);
        if (stream < 0 || static_cast<unsigned>(stream) >= input->nb_streams) return false;
        const AVStream &track = *input->streams[stream];
        if (track.codecpar->codec_type != AVMEDIA_TYPE_SUBTITLE || !IsTextSubtitle(track.codecpar->codec_id)) return false;
        for (unsigned index = 0; index < input->nb_streams; ++index) {
            if (index != static_cast<unsigned>(stream)) input->streams[index]->discard = AVDISCARD_ALL;
        }
        const auto *decoder = avcodec_find_decoder(track.codecpar->codec_id);
        codec = avcodec_alloc_context3(decoder);
        if (!codec || avcodec_parameters_to_context(codec, track.codecpar) < 0) return false;
        codec->pkt_timebase = track.time_base;
        return avcodec_open2(codec, decoder, nullptr) >= 0;
    }

    std::optional<Cue> ReadCue(int64_t origin_ms)
    {
        struct Subtitle {
            AVSubtitle data{};
            ~Subtitle() { avsubtitle_free(&data); }
        } subtitle;
        int decoded = 0;
        if (avcodec_decode_subtitle2(codec, &subtitle.data, &decoded, packet) < 0 || !decoded) return std::nullopt;
        const auto timestamp = packet->pts != AV_NOPTS_VALUE ? packet->pts : packet->dts;
        if (timestamp == AV_NOPTS_VALUE) return std::nullopt;
        const int64_t timestamp_ms = av_rescale_q(timestamp, codec->pkt_timebase, kMilliseconds);
        if (timestamp_ms == AV_NOPTS_VALUE) return std::nullopt;
        const int64_t pts = av_sat_sub64(timestamp_ms, origin_ms);
        Cue cue;
        cue.start = av_sat_add64(pts, subtitle.data.start_display_time);
        cue.end = av_sat_add64(pts, subtitle.data.end_display_time);
        for (unsigned index = 0; index < subtitle.data.num_rects; ++index) {
            const auto &rect = *subtitle.data.rects[index];
            auto text = CleanText(rect);
            if (text.empty()) continue;
            if (!cue.text.empty()) cue.text += '\n';
            cue.text += text;
        }
        if (cue.text.empty()) return std::nullopt;
        return cue;
    }
};
} // namespace

struct VideoSubtitles::Track {
    std::string name;
    std::string path;
    int stream = -1;
    int64_t origin_ms = 0;

    bool Embedded() const { return stream >= 0; }
};

// Embedded tracks can be interleaved with every video frame. Read on a separate
// cursor and publish cues as they arrive so scanning never stalls playback.
class VideoSubtitles::Reader {
public:
    explicit Reader(Track track)
        : worker_([this, track = std::move(track)] {
            try { Load(track); } catch (...) { /* Unreadable subtitles leave the video usable. */ }
        }) {}

    ~Reader()
    {
        stop_.store(true, std::memory_order_relaxed);
        worker_.join();
    }

    std::string TextAt(int64_t position)
    {
        std::lock_guard lock(mutex_);
        const auto end = std::upper_bound(cues_.begin(), cues_.end(), position,
            [](int64_t value, const Cue &cue) { return value < cue.start; });
        auto first = end;
        while (first != cues_.begin() && (first - 1)->max_end > position) --first;
        std::vector<std::string_view> visible;
        std::string text;
        for (; first != end; ++first) {
            if (first->end <= position || std::find(visible.begin(), visible.end(), first->text) != visible.end()) continue;
            visible.push_back(first->text);
            if (!text.empty()) text += '\n';
            text += first->text;
        }
        return text;
    }

private:
    void Load(const Track &track)
    {
        Decoder decoder;
        if (!decoder.Open(track.path, track.stream, stop_)) return;
        std::optional<Cue> pending;
        while (!stop_.load(std::memory_order_relaxed) && av_read_frame(decoder.input, decoder.packet) >= 0) {
            if (decoder.packet->stream_index == decoder.stream) {
                if (auto cue = decoder.ReadCue(track.origin_ms)) {
                    if (pending) {
                        pending->end = std::clamp(cue->start,
                            av_sat_add64(pending->start, 100), av_sat_add64(pending->start, 5000));
                        Publish(std::move(*pending));
                        pending.reset();
                    }
                    if (cue->end > cue->start) Publish(std::move(*cue));
                    else pending = std::move(cue);
                }
            }
            av_packet_unref(decoder.packet);
        }
        if (pending && !stop_.load(std::memory_order_relaxed)) {
            pending->end = av_sat_add64(pending->start, 5000);
            Publish(std::move(*pending));
        }
    }

    void Publish(Cue cue)
    {
        std::lock_guard lock(mutex_);
        auto insertion = std::upper_bound(cues_.begin(), cues_.end(), cue.start,
            [](int64_t value, const Cue &old) { return value < old.start; });
        auto next = cues_.insert(insertion, std::move(cue));
        auto maximum = next == cues_.begin() ? int64_t{0} : (next - 1)->max_end;
        for (; next != cues_.end(); ++next) {
            maximum = std::max(maximum, next->end);
            next->max_end = maximum;
        }
    }

    std::atomic<bool> stop_{false};
    std::mutex mutex_;
    std::vector<Cue> cues_;
    std::thread worker_;
};

VideoSubtitles::VideoSubtitles() = default;
VideoSubtitles::~VideoSubtitles() = default;

void VideoSubtitles::Open(const char *path, const AVFormatContext &movie, int64_t origin_ms)
{
    Close();
    const auto video = fs::u8path(path);
    const auto stem = video.stem().u8string();
    const auto prefix = stem + ".";
    std::error_code error;
    for (fs::directory_iterator item(video.parent_path(), error), end; !error && item != end; item.increment(error)) {
        auto extension = item->path().extension().u8string();
        for (auto &character : extension) character = static_cast<char>(std::tolower(static_cast<unsigned char>(character)));
        if (extension != ".srt" && extension != ".vtt" && extension != ".ass" && extension != ".ssa") continue;
        const auto sidecar_stem = item->path().stem().u8string();
        if (sidecar_stem != stem && sidecar_stem.compare(0, prefix.size(), prefix) != 0) continue;
        std::error_code status;
        if (item->is_regular_file(status)) {
            tracks_.push_back({item->path().filename().u8string(), item->path().u8string()});
        }
    }
    std::sort(tracks_.begin(), tracks_.end(), [](const Track &left, const Track &right) { return left.name < right.name; });
    int32_t preferred = tracks_.empty() ? 0 : 1;
    for (unsigned index = 0; index < movie.nb_streams; ++index) {
        const auto &stream = *movie.streams[index];
        if (stream.codecpar->codec_type != AVMEDIA_TYPE_SUBTITLE || !IsTextSubtitle(stream.codecpar->codec_id)) continue;
        tracks_.push_back({TrackName(stream), path, static_cast<int>(index), origin_ms});
        if (preferred == 0 && (stream.disposition & AV_DISPOSITION_DEFAULT)) {
            preferred = static_cast<int32_t>(tracks_.size());
        }
    }
    nlohmann::json entries = nlohmann::json::array();
    for (size_t index = 0; index < tracks_.size(); ++index) {
        const auto &track = tracks_[index];
        entries.push_back({{"id", index + 1}, {"name", track.name}, {"embedded", track.Embedded()}});
    }
    tracks_json_ = entries.dump(-1, ' ', false, nlohmann::json::error_handler_t::replace);
    if (!tracks_.empty()) Select(preferred == 0 ? 1 : preferred);
}

void VideoSubtitles::Close()
{
    reader_.reset();
    selected_ = 0;
    tracks_.clear();
    tracks_json_.clear();
    caption_.clear();
}

bool VideoSubtitles::Select(int32_t id)
{
    if (id < 0 || static_cast<size_t>(id) > tracks_.size()) return false;
    if (id == selected_) return true;
    auto next = id == 0 ? nullptr : std::make_unique<Reader>(tracks_[id - 1]);
    reader_ = std::move(next);
    selected_ = id;
    caption_.clear();
    return true;
}

const char *VideoSubtitles::Tracks() const
{
    return tracks_json_.empty() ? "[]" : tracks_json_.c_str();
}

const char *VideoSubtitles::TextAt(int64_t position_ms)
{
    if (!reader_) return "";
    caption_ = reader_->TextAt(position_ms);
    return caption_.c_str();
}

} // namespace aether::native_host
