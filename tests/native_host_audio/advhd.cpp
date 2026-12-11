#include "advhd_audio_mixer.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string_view>
#include <thread>

namespace {

using aether::native_host::AdvhdAudioMixer;
constexpr int kSampleRate = 48000;
constexpr size_t kBlock = 4096;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void WriteLittleEndian(std::ofstream &file, uint32_t value, size_t bytes) {
    for (size_t i = 0; i < bytes; ++i) file.put(static_cast<char>(value >> (8 * i)));
}

void WriteTones(const std::filesystem::path &path, int sample_rate = kSampleRate) {
    const int frames = sample_rate * 2;
    std::ofstream file(path, std::ios::binary);
    file.write("RIFF", 4);
    WriteLittleEndian(file, 36 + frames * 2, 4);
    file.write("WAVEfmt ", 8);
    WriteLittleEndian(file, 16, 4);
    WriteLittleEndian(file, 1, 2);
    WriteLittleEndian(file, 1, 2);
    WriteLittleEndian(file, sample_rate, 4);
    WriteLittleEndian(file, sample_rate * 2, 4);
    WriteLittleEndian(file, 2, 2);
    WriteLittleEndian(file, 16, 2);
    file.write("data", 4);
    WriteLittleEndian(file, frames * 2, 4);
    for (int frame = 0; frame < frames; ++frame) {
        const int hz = frame < sample_rate ? 220 : 440;
        const auto sample = static_cast<int16_t>(20000 * std::sin(frame * hz * 6.28318530718 / sample_rate));
        WriteLittleEndian(file, static_cast<uint16_t>(sample), 2);
    }
    Check(static_cast<bool>(file), "Write generated two-tone WAV");
}

struct StereoBlock {
    std::array<float, kBlock> left;
    std::array<float, kBlock> right;

    explicit StereoBlock(AdvhdAudioMixer &mixer) {
        Check(mixer.RenderOffline(kBlock, left.data(), right.data()), "Render the native audio graph offline");
    }

    static float Peak(const std::array<float, kBlock> &channel) {
        float peak = 0;
        for (auto sample : channel) peak = std::max(peak, std::abs(sample));
        return peak;
    }

    static double Frequency(const std::array<float, kBlock> &channel) {
        size_t rising = 0;
        for (size_t i = 1; i < channel.size(); ++i) {
            if (channel[i - 1] < 0 && channel[i] >= 0) ++rising;
        }
        return rising * static_cast<double>(kSampleRate) / channel.size();
    }
};

void ExerciseVoice(const std::filesystem::path &path) {
    AdvhdAudioMixer mixer(true);
    const auto primary = mixer.Play(path.c_str(), false, 0.7f, 0, 0);
    Check(primary && mixer.Playing(primary), "Decode and start the generated clip");
    StereoBlock preroll(mixer);
    const StereoBlock normal(mixer);
    Check(StereoBlock::Peak(normal.left) > 0.15f && std::abs(StereoBlock::Frequency(normal.left) - 220) < 20,
          "The initial output plays the 220 Hz part of the clip");

    const auto other = mixer.Play(path.c_str(), true, 0, 0, 0);
    Check(other && other != primary && mixer.Seek(primary, 1.2) && mixer.SetSpeed(primary, 0.5),
          "Seek one voice and slow it while leaving a second voice active");
    StereoBlock settle(mixer);
    const StereoBlock slowed(mixer);
    Check(StereoBlock::Peak(slowed.left) > 0.1f && std::abs(StereoBlock::Frequency(slowed.left) - 440) < 24,
          "Half-speed advancement retains the source's 440 Hz pitch after seek");
    for (int i = 0; i < 10; ++i) StereoBlock more(mixer);
    Check(StereoBlock::Peak(StereoBlock(mixer).left) > 0.1f,
          "Half speed keeps playing past the source segment's normal duration");

    Check(mixer.SetSpeed(primary, 2) && mixer.Seek(primary, 1.1), "Set the fast rate and reseek");
    StereoBlock settle_fast(mixer);
    const StereoBlock faster(mixer);
    Check(StereoBlock::Peak(faster.left) > 0.1f && std::abs(StereoBlock::Frequency(faster.left) - 440) < 24,
          "Double-speed playback retains the same source pitch");

    mixer.SetVoicePaused(primary, true);
    StereoBlock drain(mixer);
    const StereoBlock paused(mixer);
    Check(StereoBlock::Peak(paused.left) < 0.001f && mixer.Playing(primary) && mixer.Playing(other),
          "Per-voice pause retains both voices and drains its audible output");
    Check(mixer.Seek(primary, 1.1), "Seek without changing the per-voice paused state");
    mixer.SetLevel(primary, 0.7f, -1, 0);
    mixer.SetVoicePaused(primary, false);
    StereoBlock settle_pan(mixer);
    const StereoBlock panned(mixer);
    Check(StereoBlock::Peak(panned.left) > 0.1f && StereoBlock::Peak(panned.right) < 0.005f,
          "Panning one voice remains effective after time stretching");

    for (int i = 0; i < 6; ++i) StereoBlock more(mixer);
    Check(StereoBlock::Peak(StereoBlock(mixer).left) < 0.001f,
          "Double speed ends the segment before its normal duration");

    Check(!mixer.SetSpeed(primary, 0.1) && !mixer.SetSpeed(primary, 8) && !mixer.Seek(primary, -1),
          "Reject invalid seek and speed values for a live voice");
    Check(mixer.Seek(primary, 3) && !mixer.Playing(primary) && mixer.Playing(other),
          "Seeking a non-looping voice past its end completes only that voice");
    Check(mixer.Seek(other, 3) && mixer.Playing(other), "Looping voice seeks modulo the clip duration");
    mixer.Stop(other, 40);
    mixer.Tick(40);
    Check(!mixer.Playing(other), "Fade and stop release the looping voice");
}

#if defined(AETHER_TEST_PORTABLE_ADVHD_AUDIO)
void ExerciseResampledVoice(const std::filesystem::path &path) {
    AdvhdAudioMixer mixer(true);
    const auto voice = mixer.Play(path.c_str(), false, 0.7f, 0, 0);
    Check(voice, "Open the 44.1 kHz fixture");
    const StereoBlock start(mixer);
    Check(std::abs(StereoBlock::Frequency(start.left) - 220) < 20, "Resampling preserves the 220 Hz tone");
    std::array<float, kBlock> left, right;
    for (size_t offset = kBlock; offset < kSampleRate * 2 - 1;) {
        const auto frames = std::min(kBlock, kSampleRate * 2 - 1 - offset);
        Check(mixer.RenderOffline(frames, left.data(), right.data()), "Render resampled PCM");
        if (offset == kBlock * 13) {
            Check(std::abs(StereoBlock::Frequency(left) - 440) < 20, "Resampling preserves the 440 Hz tone");
        }
        offset += frames;
    }
    Check(mixer.Playing(voice) && mixer.RenderOffline(1, left.data(), right.data()) && !mixer.Playing(voice),
          "A two-second 44.1 kHz source lasts exactly 96,000 output frames at 48 kHz");
}

void ExercisePortableVoiceClocks(const std::filesystem::path &path) {
    AdvhdAudioMixer mixer(true);
    const auto left = mixer.Play(path.c_str(), true, 0.7f, -1, 0);
    const auto right = mixer.Play(path.c_str(), true, 0.7f, 1, 0);
    Check(left && right && mixer.Seek(left, 3.2), "Seek the left loop modulo two seconds");
    const StereoBlock both(mixer);
    Check(std::abs(StereoBlock::Frequency(both.left) - 440) < 20 &&
          std::abs(StereoBlock::Frequency(both.right) - 220) < 20,
          "Two active voices retain distinct sample cursors and channels");

    mixer.SetVoicePaused(left, true);
    Check(mixer.Seek(left, 0.3) && mixer.SetSpeed(left, 0.25), "Seek and change rate while individually paused");
    const StereoBlock right_only(mixer);
    Check(StereoBlock::Peak(right_only.left) == 0 && std::abs(StereoBlock::Frequency(right_only.right) - 220) < 20,
          "Pausing and changing one voice do not affect the other voice");

    mixer.SetPaused(true);
    mixer.SetVoicePaused(left, false);
    mixer.Tick(2200);
    const StereoBlock suspended(mixer);
    Check(StereoBlock::Peak(suspended.left) == 0 && StereoBlock::Peak(suspended.right) == 0 &&
          mixer.Playing(left) && mixer.Playing(right), "Session pause keeps both voice clocks intact");
    mixer.SetPaused(false);
    const StereoBlock resumed(mixer);
    Check(std::abs(StereoBlock::Frequency(resumed.left) - 220) < 20 &&
          std::abs(StereoBlock::Frequency(resumed.right) - 220) < 20,
          "Resume from the paused seek and keep the unaffected voice position");

    for (double speed : {0.25, 0.5, 2.0, 4.0}) {
        AdvhdAudioMixer duration(true);
        const auto voice = duration.Play(path.c_str(), false, 0.7f, 0, 0);
        Check(voice && duration.Seek(voice, 1.1) && duration.SetSpeed(voice, speed), "Start a timed single voice");
        const auto expected = 0.9 * kSampleRate / speed;
        size_t frames = 0;
        while (duration.Playing(voice) && frames < expected + kBlock * 2) {
            const StereoBlock audible(duration);
            frames += kBlock;
            if (frames == kBlock) {
                Check(StereoBlock::Peak(audible.left) > 0.1f &&
                      std::abs(StereoBlock::Frequency(audible.left) - 440) < 24,
                      "Supported rates preserve the 440 Hz pitch");
            }
        }
        Check(!duration.Playing(voice) && std::abs(static_cast<double>(frames) - expected) < kBlock * 1.5,
              "The voice reaches EOF at its selected rate");
        duration.Tick(0);
        Check(!duration.Seek(voice, 0), "Retired voice IDs cannot restart a clip");
    }

    mixer.Stop(left);
    Check(mixer.Seek(right, 0.8), "Start just before the source's tone transition");
    for (int i = 0; i < 4; ++i) StereoBlock advance(mixer);
    Check(mixer.SetSpeed(right, 0.5), "Change speed without reseeking a playing voice");
    const StereoBlock adjusted(mixer);
    Check(std::abs(StereoBlock::Frequency(adjusted.right) - 440) < 24,
          "A live rate change starts from the played position");

    mixer.SetLevel(right, 0, 1, 100);
    mixer.Tick(50);
    const auto fading = StereoBlock::Peak(StereoBlock(mixer).right);
    Check(std::abs(fading / StereoBlock::Peak(adjusted.right) - 0.5f) < 0.1f, "Voice gain fades during playback");
    mixer.Tick(50);
    Check(StereoBlock::Peak(StereoBlock(mixer).right) == 0 && mixer.Playing(right),
          "A silent gain fade keeps the voice alive");

    const auto tail = mixer.Play(path.c_str(), false, 0.7f, -1, 0);
    Check(tail && mixer.Seek(tail, 1.995) && mixer.SetSpeed(tail, 0.5), "Slow a short clip tail");
    Check(StereoBlock::Peak(StereoBlock(mixer).left) > 0.1f && !mixer.Playing(tail),
          "A short stretched tail produces PCM and completes");
}

void ExerciseDummyDevice(const std::filesystem::path &path) {
    const char *driver = std::getenv("SDL_AUDIODRIVER");
    if (!driver || std::string_view(driver) != "dummy") return;

    using namespace std::chrono_literals;
    AdvhdAudioMixer mixer;
    mixer.SetPaused(true);
    const auto voice = mixer.Play(path.c_str(), false, 0.7f, 0, 0);
    Check(voice && mixer.Seek(voice, 1.4) && mixer.SetSpeed(voice, 2), "Open the SDL device with a paused voice");
    mixer.SetPaused(false);
    const auto start = std::chrono::steady_clock::now();
    while (mixer.Playing(voice) && std::chrono::steady_clock::now() - start < 3s) {
        std::this_thread::sleep_for(5ms);
        mixer.Tick(5);
    }
    Check(!mixer.Playing(voice) && std::chrono::steady_clock::now() - start > 150ms,
          "The SDL callback plays the queued frames to completion");
}
#endif

} // namespace

int main(int argc, char **argv) {
    try {
        const auto path = std::filesystem::temp_directory_path() /
            ("aether-advhd-audio-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()) + ".wav");
        struct Cleanup {
            std::filesystem::path path;
            ~Cleanup() {
                std::error_code error;
                std::filesystem::remove(path, error);
            }
        } cleanup{path};
        WriteTones(path);
        ExerciseVoice(path);
#if defined(AETHER_TEST_PORTABLE_ADVHD_AUDIO)
        Cleanup resampled{path.parent_path() / (path.stem().string() + "-44100.wav")};
        WriteTones(resampled.path, 44100);
        ExerciseResampledVoice(resampled.path);
        ExercisePortableVoiceClocks(path);
        ExerciseDummyDevice(path);
#endif
        for (int i = 1; i < argc; ++i) ExerciseVoice(argv[i]);
        std::cout << "ADVHD native audio preserves pitch at half and double rate and seeks per voice\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
