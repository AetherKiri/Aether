#pragma once

#include <array>
#include <charconv>
#include <cstdint>
#include <filesystem>
#include <string>
#include <string_view>

namespace aether::native_host {

inline constexpr uint64_t kFnvOffset = 14695981039346656037ull;
inline constexpr uint64_t kLegacyFnvOffset = 1469598103934665603ull;

inline uint64_t Fnv(std::string_view text, uint64_t value = kFnvOffset) {
    for (const unsigned char byte : text) {
        value = (value ^ byte) * 1099511628211ull;
    }
    return value;
}

inline std::string Hex64(uint64_t value, bool padded = true) {
    std::array<char, 16> buffer;
    const auto converted = std::to_chars(buffer.data(), buffer.data() + buffer.size(), value, 16);
    std::string result(buffer.data(), converted.ptr);
    if (padded) result.insert(0, buffer.size() - result.size(), '0');
    return result;
}

inline std::string GodotHex(uint64_t value, size_t width = 0) {
    const bool negative = (value >> 63) != 0;
    auto digits = Hex64(negative ? 0 - value : value, false);
    const auto size = digits.size() + (negative ? 1 : 0);
    if (width > size) digits.insert(0, width - size, '0');
    if (negative) digits.insert(digits.begin(), '-');
    return digits;
}

inline std::filesystem::path ExistingLegacyKey(const std::filesystem::path &user, const std::string &prefix,
                                               uint64_t hash, size_t width) {
    namespace fs = std::filesystem;
    if (user.empty()) return {};
    auto legacy = user / fs::u8path(prefix + GodotHex(hash, width));
    std::error_code error;
    if (!fs::is_directory(legacy, error)) {
        auto native = user / fs::u8path(prefix + Hex64(hash, width != 0));
        if (fs::is_directory(native, error)) return native;
    }
    return legacy;
}

} // namespace aether::native_host
