#pragma once

#include <filesystem>
#include <optional>
#include <vector>

namespace aether::native_host {

struct SaveLocationRequest;

struct AppleOnsStorage {
    std::filesystem::path target;
    std::vector<std::filesystem::path> sources;
};

[[gnu::visibility("hidden")]] std::optional<AppleOnsStorage>
ResolveAppleOnsStorage(const SaveLocationRequest &request);

[[gnu::visibility("hidden")]] std::filesystem::path
PrepareAppleOnsWritableRoot(const SaveLocationRequest &request);

} // namespace aether::native_host
