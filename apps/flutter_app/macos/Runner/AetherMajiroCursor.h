#pragma once

#import <AppKit/AppKit.h>

#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <limits>

namespace aether::majiro_cursor {
namespace detail {

inline uint16_t Read16(const uint8_t *bytes) {
    return static_cast<uint16_t>(bytes[0] | (bytes[1] << 8));
}

inline uint32_t Read32(const uint8_t *bytes) {
    return static_cast<uint32_t>(bytes[0]) | (static_cast<uint32_t>(bytes[1]) << 8) |
           (static_cast<uint32_t>(bytes[2]) << 16) | (static_cast<uint32_t>(bytes[3]) << 24);
}

inline NSBitmapImageRep *DecodeDib(const uint8_t *bytes, size_t length, size_t width, size_t height) {
    if (length < 40) return nil;
    const size_t header = Read32(bytes);
    const auto depth = Read16(bytes + 14);
    if (header < 40 || header > length || Read32(bytes + 4) != width || Read32(bytes + 8) != height * 2 ||
        Read16(bytes + 12) != 1 || Read32(bytes + 16) != 0 ||
        (depth != 1 && depth != 4 && depth != 8 && depth != 24 && depth != 32)) return nil;
    size_t colors = Read32(bytes + 32);
    if (colors == 0 && depth <= 8) colors = size_t{1} << depth;
    if (colors > (length - header) / 4) return nil;
    const size_t begin = header + colors * 4;
    const size_t pitch = (width * depth + 31) / 32 * 4;
    const size_t maskPitch = (width + 31) / 32 * 4;
    if ((pitch + maskPitch) * height > length - begin) return nil;
    const auto *mask = bytes + begin + height * pitch;

    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:nullptr
        pixelsWide:width pixelsHigh:height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bitmapFormat:NSBitmapFormatAlphaNonpremultiplied
        bytesPerRow:width * 4 bitsPerPixel:32];
    auto *rgba = [bitmap bitmapData];
    if (!rgba) return nil;
    bool hasAlpha = false;
    for (size_t y = 0; y < height; ++y) {
        const auto *row = bytes + begin + (height - 1 - y) * pitch;
        for (size_t x = 0; x < width; ++x) {
            const auto *pixel = row + x * depth / 8;
            if (depth <= 8) {
                const auto index = (*pixel >> (8 - depth - (x * depth) % 8)) & ((1 << depth) - 1);
                if (static_cast<size_t>(index) >= colors) return nil;
                pixel = bytes + header + index * 4;
            }
            auto *target = rgba + (y * width + x) * 4;
            target[0] = pixel[2];
            target[1] = pixel[1];
            target[2] = pixel[0];
            target[3] = depth == 32 ? pixel[3] : 0;
            hasAlpha = hasAlpha || target[3] != 0;
        }
    }
    if (!hasAlpha) {
        for (size_t y = 0; y < height; ++y) {
            const auto *row = mask + (height - 1 - y) * maskPitch;
            for (size_t x = 0; x < width; ++x) {
                rgba[(y * width + x) * 4 + 3] = row[x / 8] & (0x80 >> (x % 8)) ? 0 : 255;
            }
        }
    }
    return bitmap;
}

inline NSBitmapImageRep *DecodePng(NSData *data, NSRange range, size_t width, size_t height) {
    // Check IHDR before ImageIO allocates a bitmap for the cursor entry.
    const auto *header = static_cast<const uint8_t *>(data.bytes) + range.location;
    if (range.length < 24 || std::memcmp(header + 12, "IHDR", 4) != 0) return nil;
    const auto bigEndian = [](const uint8_t *bytes) {
        return (static_cast<uint32_t>(bytes[0]) << 24) | (static_cast<uint32_t>(bytes[1]) << 16) |
               (static_cast<uint32_t>(bytes[2]) << 8) | bytes[3];
    };
    if (bigEndian(header + 16) != width || bigEndian(header + 20) != height) return nil;
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithData:[data subdataWithRange:range]];
    return bitmap.pixelsWide == width && bitmap.pixelsHigh == height ? bitmap : nil;
}

}  // namespace detail

// ReMajiro resolves loose cursor assets. Only read regular files within the
// installed game, including when a loose asset is reached through a symlink.
inline NSData *ReadAsset(const std::filesystem::path &root, const std::filesystem::path &candidate) {
    namespace fs = std::filesystem;
    if (root.empty() || !candidate.is_absolute()) return nil;
    std::error_code error;
    const auto game = fs::canonical(root, error);
    if (error) return nil;
    const auto file = fs::canonical(candidate, error);
    if (error) return nil;
    const auto relative = file.lexically_relative(game);
    if (relative.empty() || relative.is_absolute() || *relative.begin() == ".." ||
        !fs::is_regular_file(file, error)) return nil;
    NSString *path = [NSString stringWithUTF8String:file.c_str()];
    if (!path) return nil;
    return [NSData dataWithContentsOfURL:[NSURL fileURLWithPath:path]
                               options:NSDataReadingMappedIfSafe error:nil];
}

inline NSCursor *Decode(NSData *data) {
    const auto *bytes = static_cast<const uint8_t *>(data.bytes);
    const size_t size = data.length;
    if (size < 22 || detail::Read16(bytes) != 0 || detail::Read16(bytes + 2) != 2) return nil;
    const size_t count = detail::Read16(bytes + 4);
    if (count == 0 || count > (size - 6) / 16) return nil;
    const size_t entriesEnd = 6 + count * 16;
    constexpr uint8_t png[] = {137, 80, 78, 71, 13, 10, 26, 10};
    auto bestScore = std::numeric_limits<int>::max();
    NSCursor *best = nil;
    for (size_t i = 0; i < count; ++i) {
        const auto *entry = bytes + 6 + i * 16;
        const int width = entry[0] ? entry[0] : 256;
        const int height = entry[1] ? entry[1] : 256;
        const int x = detail::Read16(entry + 4);
        const int y = detail::Read16(entry + 6);
        const size_t length = detail::Read32(entry + 8);
        const size_t offset = detail::Read32(entry + 12);
        const int score = std::abs(width - 32) + std::abs(height - 32);
        if (score >= bestScore || x >= width || y >= height ||
            length < sizeof(png) || offset < entriesEnd || offset > size || length > size - offset) continue;
        NSBitmapImageRep *bitmap = std::memcmp(bytes + offset, png, sizeof(png)) == 0
            ? detail::DecodePng(data, NSMakeRange(offset, length), width, height)
            : detail::DecodeDib(bytes + offset, length, width, height);
        if (!bitmap) continue;
        NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(width, height)];
        [image addRepresentation:bitmap];
        best = [[NSCursor alloc] initWithImage:image hotSpot:NSMakePoint(x, y)];
        bestScore = score;
    }
    return best;
}

}  // namespace aether::majiro_cursor
