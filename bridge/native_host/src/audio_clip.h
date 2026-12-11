#pragma once

#include <cstdint>
#include <optional>
#include <vector>

namespace aether::native_host {

struct PcmAudioClip {
    std::vector<int16_t> samples;
    int sample_rate = 0;
};

// Decodes file-backed audio to interleaved signed 16-bit stereo.
std::optional<PcmAudioClip> DecodeAudioClip(const char *path);

} // namespace aether::native_host
