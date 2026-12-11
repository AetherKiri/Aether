#pragma once

#include <filesystem>
#include <string_view>

namespace aether::native_host {

struct SaveLocationRequest;

static inline bool IsAliceSaveRuntime(std::string_view runtime) {
    return runtime == "system3" || runtime == "xsystem35" || runtime == "xsystem4";
}

[[gnu::visibility("hidden")]]
std::filesystem::path PrepareAliceWritableRoot(const SaveLocationRequest &request);

} // namespace aether::native_host
