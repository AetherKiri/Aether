#pragma once

#include <filesystem>
#include <optional>
#include <string>

namespace aether::native_host {

void RegisterStandaloneAdvhdRuntime();
std::string AdvhdGameId(const std::filesystem::path &game_root);
std::optional<std::filesystem::path> AdvhdLegacySaveRoot(const std::filesystem::path &game_root,
                                                        const std::filesystem::path &user_root);

} // namespace aether::native_host
