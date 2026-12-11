#include "advhd_audio_mixer.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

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

void WriteTones(const std::filesystem::path &path) {
    constexpr int frames = kSampleRate * 2;
    std::ofstream file(path, std::ios::binary);
    file.write("RIFF", 4);
    WriteLittleEndian(file, 36 + frames * 2, 4);
    file.write("WAVEfmt ", 8);
    WriteLittleEndian(file, 16, 4);
    WriteLittleEndian(file, 1, 2);
    WriteLittleEndian(file, 1, 2);
    WriteLittleEndian(file, kSampleRate, 4);
    WriteLittleEndian(file, kSampleRate * 2, 4);
    WriteLittleEndian(file, 2, 2);
    WriteLittleEndian(file, 16, 2);
    file.write("data", 4);
    WriteLittleEndian(file, frames * 2, 4);
    for (int frame = 0; frame < frames; ++frame) {
        const int hz = frame < kSampleRate ? 220 : 440;
        const auto sample = static_cast<int16_t>(20000 * std::sin(frame * hz * 6.28318530718 / kSampleRate));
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
        for (int i = 1; i < argc; ++i) ExerciseVoice(argv[i]);
        std::cout << "ADVHD native audio preserves pitch at half and double rate and seeks per voice\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
