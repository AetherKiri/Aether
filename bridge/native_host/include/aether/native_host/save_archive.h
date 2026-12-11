#pragma once

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <map>
#include <string>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct SaveBank {
    std::filesystem::path root;
    // A nonempty list restricts the bank to these paths relative to root.
    // This lets a game directory hold an allowlist of saves beside assets.
    std::vector<std::string> files;
    std::vector<std::string> exclude{"cache", "font-faces"};
    // Some engines move their save bank outside the game directory but keep
    // the same directory layout inside a portable archive.
    std::string archive_directory = {};
    bool fold_excludes = false;

    bool excludes(std::string_view name) const {
        const auto fold = [](char c) { return c >= 'A' && c <= 'Z' ? static_cast<char>(c + ('a' - 'A')) : c; };
        return std::any_of(exclude.begin(), exclude.end(), [&](const auto &reserved) {
            if (!fold_excludes) return name == reserved;
            return std::equal(name.begin(), name.end(), reserved.begin(), reserved.end(),
                              [&](char a, char b) { return fold(a) == fold(b); });
        });
    }
};

using SaveBanks = std::map<std::string, SaveBank>;
using SaveArchiveFiles = std::map<std::string, std::filesystem::path>;

struct SaveArchiveResult {
    std::string error;
    size_t count = 0;
    uint64_t bytes = 0;
    bool backed_up = false;

    explicit operator bool() const { return error.empty(); }
};

// Uses Godot's aether-saves v1 ZIP format. The output must be a new file.
SaveArchiveResult ExportSaveArchive(std::string_view name, std::string_view engine,
                                   const SaveBanks &banks, const std::filesystem::path &output);

// Streams the ZIP and verifies its game identity, bank membership and SHA-256
// manifest. Verification never writes to a save bank.
SaveArchiveResult VerifySaveArchive(std::string_view name, std::string_view engine,
                                   const SaveBanks &banks, const std::filesystem::path &input);

// Verifies and stages the whole archive, writes a new backup of any existing
// saves, and applies only the archived files. A failed write rolls back
// previously applied entries without deleting unmentioned slots.
SaveArchiveResult RestoreSaveArchive(std::string_view name, std::string_view engine, const SaveBanks &banks,
                                    const std::filesystem::path &input, const std::filesystem::path &backup);

} // namespace aether::native_host
