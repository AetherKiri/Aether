#pragma once

#include "save_hash.h"

#include <filesystem>

namespace aether::native_host {

// Matches the original host's writable root. ReMajiro appends savedata.
inline std::filesystem::path MajiroSaveRoot(const std::filesystem::path &game_root,
                                            const std::filesystem::path &user_root) {
    namespace fs = std::filesystem;
    const auto game = game_root.lexically_normal();
    const auto identity = game.has_filename() ? game : game.parent_path();
    if (!identity.is_absolute() || !user_root.is_absolute()) return {};
    const auto hash = SaveDigest(identity.generic_u8string());
    return hash.empty() ? fs::path{} : user_root / "majiro" / hash;
}

} // namespace aether::native_host
