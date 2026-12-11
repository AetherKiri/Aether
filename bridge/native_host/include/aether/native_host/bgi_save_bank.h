#pragma once

#include <filesystem>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct BgiExportBank {
    std::filesystem::path root;
    std::string_view error;
};

void AppendBgiSaveBankKeys(std::vector<std::filesystem::path> &keys, std::string_view game_path);

std::filesystem::path FindBgiLegacySaveBank(const std::filesystem::path &user_root,
                                            const std::vector<std::filesystem::path> &keys);

BgiExportBank ResolveBgiExportBank(const std::filesystem::path &game_root, const std::filesystem::path &user_root);

} // namespace aether::native_host
