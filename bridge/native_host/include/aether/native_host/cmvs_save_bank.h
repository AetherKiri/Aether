#pragma once

#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct CmvsExportBank {
    std::filesystem::path root;
    std::vector<std::string> files;
    std::string_view error;
};

std::filesystem::path CmvsSaveBankPath(const std::filesystem::path &user_root, std::string_view canonical_game);

bool IsCmvsHostSaveFile(std::string_view relative);

CmvsExportBank ResolveCmvsExportBank(const std::filesystem::path &game_root, const std::filesystem::path &user_root);

} // namespace aether::native_host
