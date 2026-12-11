#pragma once

#include "managed_game_identity.h"
#include "save_hash.h"

#include <filesystem>

namespace aether::native_host {

struct SaveLocationRequest;

[[gnu::visibility("hidden")]]
std::filesystem::path PrepareMajiroWritableRoot(const SaveLocationRequest &request);

// ReMajiro appends savedata to the writable root returned here.
inline std::filesystem::path MajiroSaveRoot(const std::filesystem::path &game_root,
                                            const std::filesystem::path &user_root,
                                            const std::filesystem::path &library = {}) {
    namespace fs = std::filesystem;
    const auto game = game_root.lexically_normal();
    if (!game.is_absolute() || !user_root.is_absolute()) return {};
    auto identity = library.is_absolute() ? ManagedGameIdentity(fs::weakly_canonical(game), library) : std::string{};
    if (identity.empty()) {
        const auto legacy = game.has_filename() ? game : game.parent_path();
        identity = legacy.generic_u8string();
    }
    const auto hash = SaveDigest(identity);
    return hash.empty() ? fs::path{} : user_root / "majiro" / hash;
}

} // namespace aether::native_host
