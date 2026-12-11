#pragma once

#include <filesystem>
#include <string>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct N2SystemSaveBank {
    std::filesystem::path root;
    std::string archive_directory;
    std::string error;
    std::string profile_directory = {};
    std::filesystem::path migration_source = {};
    std::vector<std::string> migration_files = {};
};

using N2SystemMigrationFiles = bool (*)(const std::string &, const std::string &, const std::string &,
                                       std::vector<std::string> &);

// Uses the provider's validated identity. A missing identity leaves the old
// game-local route in place. Pending migration files are read-only sources.
N2SystemSaveBank ResolveN2SystemSaveBank(const std::filesystem::path &game,
                                       const std::filesystem::path &user,
                                       const std::string &identity,
                                       N2SystemMigrationFiles pending = nullptr);

bool IsN2SystemSaveFile(std::string_view relative);

} // namespace aether::native_host
