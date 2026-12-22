#pragma once

#include <filesystem>
#include <string>
#include <string_view>

namespace aether::shiinario {

inline std::filesystem::path PathFromUtf8(std::string_view utf8) {
#if defined(__cpp_char8_t)
    return std::filesystem::path(std::u8string(
        reinterpret_cast<const char8_t *>(utf8.data()),
        reinterpret_cast<const char8_t *>(utf8.data() + utf8.size())));
#else
    return std::filesystem::u8path(utf8);
#endif
}

inline std::string PathToUtf8(const std::filesystem::path &path) {
    const auto u8 = path.u8string();
    return std::string(reinterpret_cast<const char *>(u8.data()), u8.size());
}

} // namespace aether::shiinario
