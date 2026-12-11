#include "aether/native_host/apple_game_cover.h"

#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <ImageIO/ImageIO.h>

#include <array>
#include <memory>
#include <type_traits>

namespace aether::native_host {
namespace {

template<typename T>
struct ReleaseCF {
    void operator()(T value) const { CFRelease(value); }
};

template<typename T>
using CFPtr = std::unique_ptr<std::remove_pointer_t<T>, ReleaseCF<T>>;

std::vector<uint8_t> CoverPNG(CGImageSourceRef source, int max_pixels, bool from_photos = false) {
    if (!source) return {};
    const auto type = CGImageSourceGetType(source);
    if (!type || (!from_photos && !CFEqual(type, CFSTR("public.png")) &&
                  !CFEqual(type, CFSTR("public.jpeg")) && !CFEqual(type, CFSTR("org.webmproject.webp")))) {
        return {};
    }
    const CFPtr<CFNumberRef> size(CFNumberCreate(nullptr, kCFNumberIntType, &max_pixels));
    const void *keys[] = {
        kCGImageSourceCreateThumbnailFromImageAlways, kCGImageSourceCreateThumbnailWithTransform,
        kCGImageSourceThumbnailMaxPixelSize,
    };
    const void *values[] = {kCFBooleanTrue, kCFBooleanTrue, size.get()};
    const CFPtr<CFDictionaryRef> options(CFDictionaryCreate(
        nullptr, keys, values, std::size(keys), &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks));
    const CFPtr<CGImageRef> image(CGImageSourceCreateThumbnailAtIndex(source, 0, options.get()));
    if (!image) return {};
    const CFPtr<CFMutableDataRef> png(CFDataCreateMutable(nullptr, 0));
    const CFPtr<CGImageDestinationRef> destination(
        CGImageDestinationCreateWithData(png.get(), CFSTR("public.png"), 1, nullptr));
    if (!destination) return {};
    CGImageDestinationAddImage(destination.get(), image.get(), nullptr);
    if (!CGImageDestinationFinalize(destination.get())) return {};
    const auto bytes = CFDataGetBytePtr(png.get());
    return {bytes, bytes + CFDataGetLength(png.get())};
}

std::vector<uint8_t> CoverPNG(const std::string &path, int max_pixels) {
    if (path.empty()) return {};
    const CFPtr<CFURLRef> url(CFURLCreateFromFileSystemRepresentation(
        nullptr, reinterpret_cast<const UInt8 *>(path.data()), path.size(), false));
    if (!url) return {};
    const CFPtr<CGImageSourceRef> source(CGImageSourceCreateWithURL(url.get(), nullptr));
    return CoverPNG(source.get(), max_pixels);
}

GameCoverStatus StorePNG(const std::string &game_path, std::string_view png,
                         std::string_view source, std::string_view vndb_id) {
    if (png.empty()) return GameCoverStatus::InvalidImage;

    std::array<uint8_t, CC_SHA256_DIGEST_LENGTH> digest{};
    CC_SHA256(png.data(), static_cast<CC_LONG>(png.size()), digest.data());
    constexpr std::string_view hex = "0123456789abcdef";
    std::string prefix;
    for (size_t i = 0; i < 8; ++i) {
        prefix.push_back(hex[digest[i] >> 4]);
        prefix.push_back(hex[digest[i] & 0x0f]);
    }
    return SaveGameCover(game_path, png, prefix, source, vndb_id);
}

} // namespace

std::vector<uint8_t> AppleGameCoverPreview(const std::string &game_path, bool small) {
    return CoverPNG(FindGameCover(game_path).path, small ? 96 : 512);
}

std::vector<uint8_t> ReadAppleCoverImage(const std::string &image_path) {
    return CoverPNG(image_path, 2048);
}

GameCoverStatus StoreAppleGameCover(const std::string &game_path, std::string_view png) {
    return StorePNG(game_path, png, "local", {});
}

GameCoverStatus StoreAppleCoverImage(const std::string &game_path, std::string_view image,
                                     std::string_view source, std::string_view vndb_id) {
    const bool from_photos = source == "photos";
    const auto limit = (from_photos ? 64u : 16u) * 1024 * 1024;
    if ((source != "vndb" && !from_photos) || image.empty() || image.size() > limit) {
        return GameCoverStatus::InvalidImage;
    }
    const CFPtr<CFDataRef> data(CFDataCreateWithBytesNoCopy(nullptr,
        reinterpret_cast<const UInt8 *>(image.data()), image.size(), kCFAllocatorNull));
    if (!data) return GameCoverStatus::InvalidImage;
    const CFPtr<CGImageSourceRef> input(CGImageSourceCreateWithData(data.get(), nullptr));
    const auto png = CoverPNG(input.get(), 2048, from_photos);
    if (png.empty()) return GameCoverStatus::InvalidImage;
    return StorePNG(game_path, {reinterpret_cast<const char *>(png.data()), png.size()}, source, vndb_id);
}

} // namespace aether::native_host
