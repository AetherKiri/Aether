#pragma once

#include <filesystem>
#include <string>

namespace aether::native_host {

inline std::string ManagedGameIdentity(const std::filesystem::path &canonical_game,
                                       const std::filesystem::path &library) {
    if (!library.is_absolute()) return {};
    const auto relative = canonical_game.lexically_relative(std::filesystem::weakly_canonical(library));
    if (relative.empty() || relative == "." || relative.is_absolute() || *relative.begin() == "..") return {};
    return "managed:" + relative.generic_u8string();
}

} // namespace aether::native_host
