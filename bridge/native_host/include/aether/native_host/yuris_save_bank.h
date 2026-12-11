#pragma once

#include <filesystem>
#include <string_view>

namespace aether::native_host {

inline constexpr auto kYurisMigrationMarker = ".aether-yuris-migrated";

struct YurisExportBank {
    std::filesystem::path root;
    std::string_view error;
};

bool YurisBankIsUninitialized(const std::filesystem::path &local);

YurisExportBank ResolveYurisExportBank(const std::filesystem::path &game_root,
                                       const std::filesystem::path &user_root,
                                       std::string_view legacy_key);

} // namespace aether::native_host
