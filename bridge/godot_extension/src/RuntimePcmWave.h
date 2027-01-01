#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>

namespace aetherkiri::godot_host {

// Interleaved PCM16 with an optional forward loop. More elaborate RIFFs are
// delegated to the normal importer rather than guessing at their sample layout.
struct RuntimePcmWave {
    static constexpr size_t max_metadata = 64 * 1024;
    uint32_t rate = 0, offset = 0, bytes = 0, loop_begin = 0, loop_end = 0;
    uint16_t channels = 0;

    static uint16_t read16(const uint8_t *p) {
        return uint16_t(p[0] | uint16_t(p[1]) << 8);
    }
    static uint32_t read32(const uint8_t *p) {
        return uint32_t(read16(p)) | uint32_t(read16(p + 2)) << 16;
    }

    // Only read chunk headers, the PCM format and the loop descriptor.
    // Some editors place cue points and broadcast metadata before the data
    // chunk and others append them. Never import the samples twice.
    template <typename ReadAt>
    bool parse(uint64_t length, ReadAt read_at) {
        uint8_t buf[60];
        if (length <= 44 || length > 128u * 1024 * 1024 ||
            !read_at(0, buf, 12) || std::memcmp(buf, "RIFF", 4) ||
            read32(buf + 4) != length - 8 || std::memcmp(buf + 8, "WAVE", 4)) return false;
        RuntimePcmWave wave;
        bool has_sampler = false;
        uint32_t metadata = 0;
        unsigned chunks = 0;
        for (uint32_t pos = 12; pos < length;) {
            if (++chunks > 64 || length - pos < 8 || !read_at(pos, buf, 8)) return false;
            pos += 8;
            const auto size = read32(buf + 4);
            if (size > length - pos || size + (size & 1) > length - pos) return false;
            if (!std::memcmp(buf, "data", 4)) {
                if (!wave.channels || wave.bytes || !size || size % (2 * wave.channels)) return false;
                wave.offset = pos;
                wave.bytes = size;
            } else if (!std::memcmp(buf, "fmt ", 4)) {
                if (wave.channels || size != 16 || !read_at(pos, buf, 16)) return false;
                wave.channels = read16(buf + 2);
                wave.rate = read32(buf + 4);
                if (read16(buf) != 1 || (wave.channels != 1 && wave.channels != 2) ||
                    wave.rate < 8000 || wave.rate > 192000 ||
                    read32(buf + 8) != wave.rate * 2 * wave.channels ||
                    read16(buf + 12) != 2 * wave.channels || read16(buf + 14) != 16) return false;
            } else if (!std::memcmp(buf, "smpl", 4)) {
                // One-shot effects may have only the fixed sampler header.
                // Accept exactly zero or one forward loop with no sampler data.
                if (has_sampler || (size != 36 && size != 60) || !read_at(pos, buf, size) ||
                    read32(buf + 32) != 0 || read32(buf + 28) != (size - 36) / 24) return false;
                has_sampler = true;
                if (size == 60) {
                    if (read32(buf + 40) != 0) return false;
                    wave.loop_begin = read32(buf + 44);
                    wave.loop_end = read32(buf + 48);
                    if (wave.loop_end <= wave.loop_begin) return false;
                }
            } else {
                if (std::memcmp(buf, "LIST", 4) && std::memcmp(buf, "cue ", 4) &&
                    std::memcmp(buf, "JUNK", 4) && std::memcmp(buf, "r64m", 4) &&
                    std::memcmp(buf, "inst", 4) && std::memcmp(buf, "id3 ", 4) &&
                    std::memcmp(buf, "bext", 4) && std::memcmp(buf, "_PMX", 4) &&
                    std::memcmp(buf, "iXML", 4) && std::memcmp(buf, "SAUR", 4) &&
                    std::memcmp(buf, "CDif", 4) && std::memcmp(buf, "SMED", 4) &&
                    std::memcmp(buf, "ID3 ", 4)) return false;
                metadata += 8 + size + (size & 1);
                if (metadata > max_metadata) return false;
            }
            pos += size + (size & 1);
        }
        if (!wave.bytes) return false;
        if (!wave.loop_end) wave.loop_end = wave.frames();
        if (wave.loop_begin >= wave.loop_end || wave.loop_end > uint32_t(wave.frames()))
            return false;
        *this = wave;
        return true;
    }
    int32_t frames() const { return channels ? int32_t(bytes / (2 * channels)) : 0; }
};
} // namespace aetherkiri::godot_host
