#pragma once

#include <filesystem>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct SaveLocationRequest;

[[gnu::visibility("hidden")]] std::string RfvpEncodingOption(std::string_view value);

#if defined(__APPLE__)
struct AppleRfvpStorage {
    std::filesystem::path local;
    std::filesystem::path preview;
    std::filesystem::path source;
    std::vector<std::string> files;
    bool preview_safe = false;
};

[[gnu::visibility("hidden")]] std::optional<AppleRfvpStorage>
ResolveAppleRfvpStorage(const SaveLocationRequest &request);

// A nonempty result is an owned scratch directory, used only during startup.
[[gnu::visibility("hidden")]] std::filesystem::path StageAppleRfvpSaves(
    const SaveLocationRequest &request, const std::filesystem::path &cache);
#endif

} // namespace aether::native_host
