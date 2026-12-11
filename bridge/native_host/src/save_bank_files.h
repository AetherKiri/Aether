#pragma once

#include "aether/native_host/save_archive.h"
#include "aether/native_host/nexas_save_bank.h"

#include <algorithm>
#include <filesystem>
#include <string_view>
#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#endif

namespace aether::native_host {

inline constexpr auto kMarker = ".aether-local-bank-v1";
inline constexpr auto kQlieLegacyBankMarker = ".aether-save-bank";
inline constexpr std::string_view kStagePrefix = ".aether-save-stage-";
inline constexpr std::string_view kWriteProbePrefix = ".aether-save-write-";

inline bool IsSystemSaveMetadata(std::string_view file) {
    return file == ".DS_Store" || file == "Thumbs.db" || file == "desktop.ini" ||
        file == "krkr.console.log";
}

inline bool IsSaveMetadata(std::string_view file) {
    return file == kMarker || IsSystemSaveMetadata(file);
}

inline bool Within(const std::filesystem::path &parent, const std::filesystem::path &child) {
    const auto relative = child.lexically_relative(parent);
    return !relative.empty() && !relative.is_absolute() && *relative.begin() != "..";
}

inline bool SafeBankBelow(const std::filesystem::path &anchor, const std::filesystem::path &bank) {
    namespace fs = std::filesystem;
    if (anchor == bank) return true;
    if (!Within(anchor, bank)) return false;
    auto directory = anchor;
    for (const auto &component : bank.lexically_relative(anchor)) {
        directory /= component;
        std::error_code error;
        const auto status = fs::symlink_status(directory, error);
        if (error == std::errc::no_such_file_or_directory) return true;
        if (error || !fs::is_directory(status)) return false;
    }
    return true;
}

inline bool HasSaveBankMarker(const std::filesystem::path &path) {
    std::error_code error;
    return std::filesystem::is_regular_file(std::filesystem::symlink_status(path, error));
}

inline bool CanWriteSaveBank(const std::filesystem::path &base, const std::filesystem::path &bank) {
    namespace fs = std::filesystem;
    if (!SafeBankBelow(base, bank)) return false;
    auto directory = bank;
    std::error_code error;
    while (directory != base && !fs::is_directory(directory, error)) directory = directory.parent_path();
#if defined(_WIN32)
    return _waccess(directory.c_str(), 2) == 0;
#else
    return access(directory.c_str(), W_OK | X_OK) == 0;
#endif
}

inline bool LegacyBankHasSaveFiles(const std::filesystem::path &base, const SaveBank &bank, bool nexas = false) {
    namespace fs = std::filesystem;
    if (base.empty() || !SafeBankBelow(base, bank.root)) return false;
    std::error_code error;
    for (fs::recursive_directory_iterator it(bank.root, error), end; !error && it != end; it.increment(error)) {
        const auto name = it->path().filename().u8string();
        if (name.compare(0, kStagePrefix.size(), kStagePrefix) == 0 ||
            (it.depth() == 0 && bank.excludes(name))) {
            it.disable_recursion_pending();
        } else if (nexas && fs::is_directory(it->symlink_status(error)) &&
                   IsNexasSlotLock(it->path().lexically_relative(bank.root).generic_u8string())) {
            return true;
        } else if (!IsSaveMetadata(name) && name.compare(0, kWriteProbePrefix.size(), kWriteProbePrefix) != 0 &&
                   fs::is_regular_file(it->symlink_status(error))) {
            return true;
        }
        if (error) break;
    }
    return false;
}

} // namespace aether::native_host
