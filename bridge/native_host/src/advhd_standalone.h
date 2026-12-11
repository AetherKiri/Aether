#pragma once

#include <filesystem>
#include <optional>

namespace aether::native_host {

void RegisterStandaloneAdvhdRuntime();
std::optional<std::filesystem::path> AdvhdLegacySaveRoot(const std::filesystem::path &game_root,
                                                        const std::filesystem::path &user_root);

} // namespace aether::native_host
