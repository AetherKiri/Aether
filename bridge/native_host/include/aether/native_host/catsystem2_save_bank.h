#pragma once

#include <filesystem>

namespace aether::native_host {

struct CatSystem2Storage {
    std::filesystem::path writable_root;
    std::filesystem::path fallback;
    std::filesystem::path older;
};

CatSystem2Storage ResolveCatSystem2SaveStorage(const std::filesystem::path &game,
                                             const std::filesystem::path &user,
                                             const std::filesystem::path &original_user = {});

std::filesystem::path ResolveCatSystem2ExportBank(const std::filesystem::path &game,
                                                 const std::filesystem::path &user);

} // namespace aether::native_host
