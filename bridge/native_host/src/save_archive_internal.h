#pragma once

#include "aether/native_host/save_archive.h"

#include <functional>

namespace aether::native_host {

// Runs preparation only after the complete input has been verified and
// staged. The backup includes files brought forward by preparation.
SaveArchiveResult RestorePreparedSaveArchive(std::string_view name, std::string_view engine,
                                            const SaveBanks &banks, const std::filesystem::path &input,
                                            const std::filesystem::path &backup,
                                            const std::function<std::string()> &prepare,
                                            const std::filesystem::path &scratch_root = {});

} // namespace aether::native_host
