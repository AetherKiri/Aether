#include "aether/native_host/video_session.h"

extern "C" {
#include <libavformat/avformat.h>
}

#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <thread>

#include <nlohmann/json.hpp>

namespace {

using namespace std::chrono_literals;
constexpr int kWidth = 64;
constexpr int kHeight = 48;
constexpr int kFrames = 10;
constexpr int kRate = 25;
constexpr int kSampleRate = 44100;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

struct Fixture {
    AVFormatContext *muxer = nullptr;
    AVPacket *packet = av_packet_alloc();
    ~Fixture() {
        av_packet_free(&packet);
        if (muxer) {
            avio_closep(&muxer->pb);
            avformat_free_context(muxer);
        }
    }

    void Packet(AVStream *stream, int64_t pts, int64_t duration, int size) {
        Check(av_new_packet(packet, size) == 0, "allocate fixture packet");
        packet->pts = pts;
        packet->dts = pts;
        packet->duration = duration;
        packet->flags = AV_PKT_FLAG_KEY;
        packet->stream_index = stream->index;
    }
};

void WriteFixture(const std::filesystem::path &path, bool with_audio, int frame_count = kFrames) {
    Fixture fixture;
    const std::string name = path.u8string();
    Check(fixture.packet &&
        avformat_alloc_output_context2(&fixture.muxer, nullptr, "avi", name.c_str()) == 0,
        "create AVI fixture");
    auto *video = avformat_new_stream(fixture.muxer, nullptr);
    Check(video, "create video fixture stream");
    video->time_base = {1, kRate};
    video->codecpar->codec_type = AVMEDIA_TYPE_VIDEO;
    video->codecpar->codec_id = AV_CODEC_ID_RAWVIDEO;
    video->codecpar->format = AV_PIX_FMT_BGR24;
    video->codecpar->width = kWidth;
    video->codecpar->height = kHeight;
    video->codecpar->bits_per_coded_sample = 24;
    AVStream *audio = nullptr;
    if (with_audio) {
        audio = avformat_new_stream(fixture.muxer, nullptr);
        Check(audio, "create audio fixture stream");
        audio->time_base = {1, kSampleRate};
        audio->codecpar->codec_type = AVMEDIA_TYPE_AUDIO;
        audio->codecpar->codec_id = AV_CODEC_ID_PCM_S16LE;
        audio->codecpar->sample_rate = kSampleRate;
        audio->codecpar->bits_per_coded_sample = 16;
        av_channel_layout_default(&audio->codecpar->ch_layout, 1);
    }
    Check(avio_open(&fixture.muxer->pb, name.c_str(), AVIO_FLAG_WRITE) == 0 &&
        avformat_write_header(fixture.muxer, nullptr) == 0, "write AVI fixture header");
    for (int frame = 0; frame < frame_count; ++frame) {
        fixture.Packet(video, frame, 1, kWidth * kHeight * 3);
        for (int i = 0; i < kWidth * kHeight; ++i) {
            fixture.packet->data[i * 3] = 0;
            fixture.packet->data[i * 3 + 1] = static_cast<uint8_t>(20 * frame);
            fixture.packet->data[i * 3 + 2] = 240;
        }
        Check(av_interleaved_write_frame(fixture.muxer, fixture.packet) == 0, "mux fixture video frame");
        if (audio) {
            constexpr int samples = kSampleRate / kRate;
            fixture.Packet(audio, frame * samples, samples, samples * 2);
            for (int sample = 0; sample < samples; ++sample) {
                const uint16_t amplitude = sample % 100 < 50 ? 1200 : 64336;
                fixture.packet->data[sample * 2] = static_cast<uint8_t>(amplitude);
                fixture.packet->data[sample * 2 + 1] = static_cast<uint8_t>(amplitude >> 8);
            }
            Check(av_interleaved_write_frame(fixture.muxer, fixture.packet) == 0, "mux fixture audio packet");
        }
    }
    Check(av_write_trailer(fixture.muxer) == 0, "finish AVI fixture");
}

uint64_t InspectFrame(const aether_video_session *session, uint8_t green)
{
    aether_video_frame frame{};
    const auto *pixels = aether_video_session_frame(session, &frame);
    Check(pixels && frame.width == kWidth && frame.height == kHeight && frame.stride_bytes == kWidth * 4,
          "read a complete RGBA frame");
    if (pixels[0] != 240 || pixels[1] != green || pixels[2] != 0 || pixels[3] != 255) {
        throw std::runtime_error("Expected green channel " + std::to_string(green) +
                                 ", got " + std::to_string(pixels[1]));
    }
    return frame.serial;
}

void TestPlayback(const std::filesystem::path &root)
{
    const auto silent = (root / "silent.avi").u8string();
    const auto voiced = (root / "voiced.avi").u8string();
    WriteFixture(std::filesystem::u8path(silent), false);
    WriteFixture(std::filesystem::u8path(voiced), true);
    std::unique_ptr<aether_video_session, decltype(&aether_video_session_destroy)>
        session(aether_video_session_create(), aether_video_session_destroy);
    auto *player = session.get();
    Check(player && aether_video_session_state(player).status == AETHER_VIDEO_IDLE, "start idle");
    Check(!aether_video_session_open(player, (root / "missing.avi").u8string().c_str()) &&
          aether_video_session_state(player).status == AETHER_VIDEO_FAILED &&
          aether_video_session_error(player), "report missing file");

    Check(aether_video_session_open(player, silent.c_str()), "open silent AVI");
    const auto opened = aether_video_session_state(player);
    Check(opened.status == AETHER_VIDEO_PLAYING && opened.duration_ms == 400 &&
          opened.seekable && opened.position_ms == 0, "report seekable duration while playing");
    const auto first = InspectFrame(player, 0);
    aether_video_session_tick(player, 39);
    Check(InspectFrame(player, 0) == first, "honor the video clock");
    aether_video_session_tick(player, 1);
    Check(InspectFrame(player, 20) == first + 1, "advance the texture serial");
    aether_video_session_set_paused(player, true);
    Check(aether_video_session_seek(player, 221), "seek forward while paused");
    Check(InspectFrame(player, 100) > first + 1, "display the frame at the seek position");
    aether_video_session_tick(player, 500);
    auto state = aether_video_session_state(player);
    Check(state.status == AETHER_VIDEO_PAUSED && state.position_ms == 221,
          "retain pause and position while seeking");
    aether_video_session_set_paused(player, false);
    aether_video_session_tick(player, 400);
    Check(aether_video_session_state(player).status == AETHER_VIDEO_ENDED, "end at the final frame");
    const auto last = InspectFrame(player, 180);
    Check(aether_video_session_seek(player, 0) && InspectFrame(player, 0) > last,
          "restart an ended video");

    if (!aether_video_session_open(player, voiced.c_str())) {
        const auto *error = aether_video_session_error(player);
        throw std::runtime_error(error ? error : "open AVI with audio");
    }
    aether_video_session_tick(player, 0);
    aether_video_session_set_paused(player, true);
    Check(aether_video_session_seek(player, 218), "seek across a queued audio buffer");
    InspectFrame(player, 100);
    aether_video_session_tick(player, 100);
    Check(aether_video_session_state(player).position_ms == 218, "freeze the audio clock while paused");
    aether_video_session_set_paused(player, false);
    const auto deadline = std::chrono::steady_clock::now() + 3s;
    bool advanced = false;
    while (aether_video_session_state(player).status == AETHER_VIDEO_PLAYING &&
           std::chrono::steady_clock::now() < deadline) {
        std::this_thread::sleep_for(10ms);
        aether_video_session_tick(player, 10);
        advanced |= aether_video_session_state(player).position_ms > 218;
    }
    Check(advanced && aether_video_session_state(player).status == AETHER_VIDEO_ENDED,
          "drain audio from the seek position");
    InspectFrame(player, 180);
}

int64_t AdvanceWallClock(aether_video_session *player, std::chrono::milliseconds duration)
{
    auto previous = std::chrono::steady_clock::now();
    const auto start = previous;
    while (previous - start < duration) {
        std::this_thread::sleep_for(10ms);
        const auto now = std::chrono::steady_clock::now();
        const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - previous);
        aether_video_session_tick(player, static_cast<uint32_t>(elapsed.count()));
        previous += elapsed;
        Check(aether_video_session_state(player).status != AETHER_VIDEO_FAILED, "rate playback must keep decoding");
    }
    return std::chrono::duration_cast<std::chrono::milliseconds>(previous - start).count();
}

void TestRate(const std::filesystem::path &root)
{
    const auto silent = (root / "silent.avi").u8string();
    const auto voiced = root / "voiced-rate.avi";
    WriteFixture(voiced, true, 10 * kRate);
    std::unique_ptr<aether_video_session, decltype(&aether_video_session_destroy)>
        session(aether_video_session_create(), aether_video_session_destroy);
    auto *player = session.get();
    Check(aether_video_session_rate(player) == 0.0 && !aether_video_session_set_rate(player, 2.0),
          "idle session has no playback rate");
    Check(aether_video_session_open(player, silent.c_str()) && aether_video_session_rate(player) == 1.0,
          "each new video starts at the original rate");
    Check(aether_video_session_set_rate(player, 0.75), "set the silent clock rate");
    for (int tick = 0; tick < 53; ++tick) aether_video_session_tick(player, 1);
    Check(aether_video_session_state(player).position_ms == 39, "keep fractional silent time between ticks");
    InspectFrame(player, 0);
    aether_video_session_tick(player, 1);
    InspectFrame(player, 20);
    Check(!aether_video_session_set_rate(player, std::nan("")) &&
          !aether_video_session_set_rate(player, std::numeric_limits<double>::infinity()) &&
          !aether_video_session_set_rate(player, 0.25) && !aether_video_session_set_rate(player, 3.0) &&
          aether_video_session_rate(player) == 0.75, "invalid rates leave the current one unchanged");
    aether_video_session_set_paused(player, true);
    Check(aether_video_session_set_rate(player, 2.0) && aether_video_session_seek(player, 80),
          "set speed and seek while paused");
    aether_video_session_tick(player, 40);
    Check(aether_video_session_state(player).position_ms == 80, "rate changes preserve pause");
    aether_video_session_set_paused(player, false);
    aether_video_session_tick(player, 40);
    Check(aether_video_session_state(player).position_ms == 160, "resume at the selected rate");
    InspectFrame(player, 80);

    Check(aether_video_session_open(player, voiced.u8string().c_str()), "open audio fixture for rate changes");
    if (aether_video_session_rate(player) == 0.0) return;
    Check(aether_video_session_rate(player) == 1.0 &&
          aether_video_session_set_rate(player, 2.0), "apply 2x without converting the media position");
    AdvanceWallClock(player, 350ms);
    const auto fast_start = aether_video_session_state(player).position_ms;
    const auto fast_wall = AdvanceWallClock(player, 460ms);
    const auto fast_delta = aether_video_session_state(player).position_ms - fast_start;
    Check(fast_delta >= fast_wall * 1.65 && fast_delta <= fast_wall * 2.35,
          "the audio-master timeline advances at approximately twice wall time");

    const auto before_switch = aether_video_session_state(player).position_ms;
    Check(aether_video_session_set_rate(player, 1.25) && aether_video_session_set_rate(player, 0.5) &&
          aether_video_session_rate(player) == 0.5 &&
          aether_video_session_state(player).position_ms == before_switch,
          "the latest rate changes the tempo without resetting the media position");
    AdvanceWallClock(player, 550ms);
    const auto slow_start = aether_video_session_state(player).position_ms;
    const auto slow_wall = AdvanceWallClock(player, 560ms);
    const auto slow_delta = aether_video_session_state(player).position_ms - slow_start;
    Check(slow_delta >= slow_wall * 0.33 && slow_delta <= slow_wall * 0.67,
          "half speed drives the existing audio and video clock");

    Check(aether_video_session_set_rate(player, 1.0), "leave half speed with queued audio");
    AdvanceWallClock(player, 490ms);
    const auto switched_start = aether_video_session_state(player).position_ms;
    const auto switched_wall = AdvanceWallClock(player, 300ms);
    const auto switched_delta = aether_video_session_state(player).position_ms - switched_start;
    Check(switched_delta >= switched_wall * 0.8 && switched_delta <= switched_wall * 1.25,
          "queued audio cannot hold playback at half speed after switching");

    aether_video_session_set_paused(player, true);
    Check(aether_video_session_set_rate(player, 0.5) && aether_video_session_seek(player, 8000),
          "reseed the audio tempo after a seek");
    AdvanceWallClock(player, 110ms);
    Check(aether_video_session_rate(player) == 0.5 && aether_video_session_state(player).position_ms == 8000,
          "pause and seek preserve the selected audio rate");
    Check(aether_video_session_set_rate(player, 1.0), "go back to the original live tempo");
    aether_video_session_set_paused(player, false);
    AdvanceWallClock(player, 600ms);
    const auto normal_start = aether_video_session_state(player).position_ms;
    const auto normal_wall = AdvanceWallClock(player, 300ms);
    const auto normal_delta = aether_video_session_state(player).position_ms - normal_start;
    Check(normal_delta >= normal_wall * 0.75 && normal_delta <= normal_wall * 1.25,
          "reset the audio clock to real time after changing back to 1x");
}

void ExpectCaption(aether_video_session *player, std::string_view expected)
{
    std::string actual;
    const auto deadline = std::chrono::steady_clock::now() + 2s;
    do {
        actual = aether_video_session_subtitle_text(player);
        if (actual == expected) return;
        std::this_thread::sleep_for(10ms);
    } while (std::chrono::steady_clock::now() < deadline);
    throw std::runtime_error("Expected subtitle '" + std::string(expected) + "', got '" + actual + "'");
}

void TestSubtitles(const std::filesystem::path &root, const std::filesystem::path &fixture)
{
    const auto path = root / "clip.mp4";
    std::filesystem::copy_file(fixture, path);
    std::unique_ptr<aether_video_session, decltype(&aether_video_session_destroy)>
        session(aether_video_session_create(), aether_video_session_destroy);
    auto *player = session.get();
    Check(aether_video_session_open(player, path.u8string().c_str()), "open MP4 with embedded text tracks");
    auto tracks = nlohmann::json::parse(aether_video_session_subtitle_tracks(player));
    Check(tracks.size() == 2 && tracks[0]["name"] == "eng" && tracks[1]["name"] == "jpn" &&
          tracks[1]["embedded"] == true, "enumerate embedded text tracks in stream order");
    Check(aether_video_session_selected_subtitle(player) == 2, "prefer the default embedded track");
    aether_video_session_set_paused(player, true);
    Check(aether_video_session_seek(player, 5000), "seek into the default embedded cue");
    ExpectCaption(player, "内蔵の字幕");
    Check(aether_video_session_select_subtitle(player, 1), "select an alternate embedded track");
    ExpectCaption(player, "Embedded English");
    Check(!aether_video_session_select_subtitle(player, 3) &&
          aether_video_session_selected_subtitle(player) == 1, "an invalid selection retains the active track");
    Check(aether_video_session_seek(player, 9000), "seek to the exact cue end");
    ExpectCaption(player, "");
    Check(aether_video_session_seek(player, 4000), "seek back to the exact cue start");
    ExpectCaption(player, "Embedded English");
    if (aether_video_session_rate(player) != 0.0) {
        Check(aether_video_session_set_rate(player, 2.0) && aether_video_session_seek(player, 3700),
              "seek to just before the subtitle at 2x");
        ExpectCaption(player, "");
        aether_video_session_set_paused(player, false);
        AdvanceWallClock(player, 390ms);
        Check(aether_video_session_state(player).position_ms >= 4000, "cross the cue on the source timeline");
        ExpectCaption(player, "Embedded English");
    }

    std::ofstream(root / "clip.en.SRT")
        << "1\n00:00:04,000 --> 00:00:09,000\n<b>First, line</b>\n\n"
           "2\n00:00:04,500 --> 00:00:08,000\nSecond line\n\n"
           "3\n00:00:05,000 --> 00:00:06,000\nSecond line\n";
    std::ofstream(root / "clip.zh.VTT") << "WEBVTT\n\n00:04.000 --> 00:09.000\n浏览字幕\n";
    std::ofstream(root / "clip.zz.ASS")
        << "[Script Info]\nScriptType: v4.00+\n[Events]\n"
           "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
           "Dialogue: 0,0:00:04.00,0:00:09.00,Default,,0,0,0,,{\\i1}ASS text\\Nwith a comma, too\n";
    std::ofstream(root / "clip.zz.SSA")
        << "[Script Info]\nScriptType: v4.00\n[Events]\n"
           "Format: Marked, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n"
           "Dialogue: Marked=0,0:00:04.00,0:00:09.00,Default,,0,0,0,,SSA text\n";
    std::ofstream(root / "clip-extra.srt") << "not a matching filename";

    Check(aether_video_session_open(player, path.u8string().c_str()), "replace a session with new sidecars available");
    tracks = nlohmann::json::parse(aether_video_session_subtitle_tracks(player));
    Check(tracks.size() == 6 && tracks[0]["name"] == "clip.en.SRT" && tracks[0]["embedded"] == false &&
          tracks[1]["name"] == "clip.zh.VTT" && tracks[5]["name"] == "jpn",
          "discover matching sidecars in name order before the embedded tracks");
    Check(aether_video_session_selected_subtitle(player) == 1, "prefer the first matching sidecar");
    aether_video_session_set_paused(player, true);
    Check(aether_video_session_seek(player, 5200), "seek into the overlapping sidecar cues");
    ExpectCaption(player, "First, line\nSecond line");
    Check(aether_video_session_select_subtitle(player, 2), "select WebVTT");
    ExpectCaption(player, "浏览字幕");
    Check(aether_video_session_select_subtitle(player, 3), "select ASS");
    ExpectCaption(player, "ASS text\nwith a comma, too");
    Check(aether_video_session_select_subtitle(player, 4), "select SSA");
    ExpectCaption(player, "SSA text");
    Check(aether_video_session_select_subtitle(player, 0), "disable subtitles");
    ExpectCaption(player, "");
}
} // namespace

int main(int argc, char **argv)
{
    const auto root = std::filesystem::temp_directory_path() /
        ("aether-video-session-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    int result = 0;
    try {
        if (argc == 3 && std::string_view(argv[1]) == "--fixture") {
            WriteFixture(std::filesystem::u8path(argv[2]), false, 30 * kRate);
            return 0;
        }
        std::filesystem::create_directory(root);
        TestPlayback(root);
        TestRate(root);
        if (argc == 2) TestSubtitles(root, std::filesystem::u8path(argv[1]));
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        result = 1;
    }
    std::error_code cleanup;
    std::filesystem::remove_all(root, cleanup);
    return result;
}
