#pragma once

#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct RenpyExportBank {
    std::filesystem::path root;
    std::vector<std::string> exclude;
    std::string error;
};

// The key is Godot's SHA-256 of its original game path or managed user:// identity.
RenpyExportBank ResolveRenpyExportBank(const std::filesystem::path &game_root,
                                     const std::filesystem::path &user_root,
                                     std::string_view legacy_key);

} // namespace aether::native_host
