#pragma once

#include <filesystem>
#include <string_view>

namespace aether::native_host {

constexpr std::string_view kTyranoStorage = "local_storage.json";
constexpr std::string_view kTyranoStorageBackup = "local_storage.json.bak";
constexpr std::string_view kTyranoStoragePending = "local_storage.json.new";

static inline std::string_view CommittedTyranoStorage(const std::filesystem::path &bank) {
    const auto regular_file = [&](std::string_view name) {
        std::error_code error;
        return std::filesystem::is_regular_file(std::filesystem::symlink_status(bank / name, error));
    };
    // Android's AtomicFile backup is the last committed value.
    if (regular_file(kTyranoStorageBackup)) return kTyranoStorageBackup;
    return regular_file(kTyranoStorage) ? kTyranoStorage : std::string_view{};
}

} // namespace aether::native_host
