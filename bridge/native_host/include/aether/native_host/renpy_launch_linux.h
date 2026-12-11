#pragma once

#include <filesystem>
#include <string>

namespace aether::native_host {

struct LinuxRenpyLaunch {
    std::filesystem::path manifest;
    std::string error;
};

LinuxRenpyLaunch PrepareLinuxRenpyLaunch(const char *game_root,
                                        const std::filesystem::path &app_storage,
                                        const std::filesystem::path &legacy_storage,
                                        const std::filesystem::path &sdk,
                                        const std::filesystem::path &data);

} // namespace aether::native_host
