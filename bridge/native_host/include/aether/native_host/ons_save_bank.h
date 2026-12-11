#pragma once

#include <filesystem>
#include <map>
#include <string>
#include <vector>

namespace aether::native_host {

struct OnsExportBank {
    std::filesystem::path root;
    std::map<std::string, std::filesystem::path> files;
    std::string error;
};

std::string OnsSaveDirectoryPrefix(const std::filesystem::path &game_root);

bool FindMissingOnsSaveFiles(const std::filesystem::path &target,
                             const std::vector<std::filesystem::path> &sources,
                             std::map<std::string, std::filesystem::path> &files);

OnsExportBank ResolveOnsExportBank(const std::filesystem::path &game_root, const std::filesystem::path &user_root);

} // namespace aether::native_host
