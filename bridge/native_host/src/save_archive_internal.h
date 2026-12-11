#pragma once

#include "aether/native_host/save_archive.h"

#include <functional>

namespace aether::native_host {

struct SaveArchiveSource {
    std::string_view bank;
    std::string_view member;
    std::string_view filename;
};

using SaveArchiveFiles = std::map<std::string, std::filesystem::path>;

// Reads one archive member from a different file in the same bank.
[[gnu::visibility("hidden")]] SaveArchiveResult ExportSaveArchiveWithSource(std::string_view name, std::string_view engine,
    const SaveBanks &banks, const std::filesystem::path &output, const SaveArchiveSource &source);

// Adds approved files from another directory without replacing entries in the banks.
[[gnu::visibility("hidden")]] SaveArchiveResult ExportSaveArchiveWithOverlay(std::string_view name, std::string_view engine,
    const SaveBanks &banks, const std::filesystem::path &output, const SaveArchiveFiles &overlay);

// Runs preparation only after the complete input has been verified and
// staged. The backup includes files brought forward by preparation.
SaveArchiveResult RestorePreparedSaveArchive(std::string_view name, std::string_view engine,
                                            const SaveBanks &banks, const std::filesystem::path &input,
                                            const std::filesystem::path &backup,
                                            const std::function<std::string()> &prepare,
                                            const std::filesystem::path &scratch_root = {});

} // namespace aether::native_host
