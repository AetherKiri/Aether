#pragma once

#include <filesystem>

namespace aether::native_host {

#if defined(__APPLE__)
struct SaveLocationRequest;

// BGI imports title-matched slots from the authorized historical UserData.
[[gnu::visibility("hidden")]] std::filesystem::path
AppleBgiLegacyUserData(const std::filesystem::path &user_root);

// Seeds the per-game bank before the provider opens it.
[[gnu::visibility("hidden")]] std::filesystem::path
PrepareAppleBgiWritableRoot(const SaveLocationRequest &request);
#endif

} // namespace aether::native_host
