#pragma once

#include "save_bank_files.h"

#include <filesystem>
#include <string_view>

namespace aether::native_host {
constexpr auto kRenpyMarker = ".aether-renpy-migrated";

static inline bool HasRenpySave(const std::filesystem::path &root, bool accept_marker = true) {
    namespace fs = std::filesystem;
    std::error_code error;
    for (fs::recursive_directory_iterator it(root, error), end; !error && it != end; it.increment(error)) {
        const auto file = it->path().filename().u8string();
        if (file.compare(0, kStagePrefix.size(), kStagePrefix) == 0) {
            it.disable_recursion_pending();
        } else if (!IsSaveMetadata(file) && file.compare(0, kWriteProbePrefix.size(), kWriteProbePrefix) != 0 &&
                   fs::is_regular_file(it->symlink_status(error))) {
            // A root marker still applies after the user deletes all slots.
            if (file != kRenpyMarker || (accept_marker && it.depth() == 0)) return true;
        }
        if (error) break;
    }
    return static_cast<bool>(error);
}

#if defined(__APPLE__)
struct SaveLocationRequest;

[[gnu::visibility("hidden")]]
std::filesystem::path PrepareAppleRenpyStorage(const SaveLocationRequest &request);
#endif
} // namespace aether::native_host
