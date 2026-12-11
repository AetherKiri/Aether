#pragma once

#include <filesystem>

namespace aether::native_host {

#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
struct SaveLocationRequest;

// Returns the authorized per-game directory for the provider to import.
[[gnu::visibility("hidden")]] std::filesystem::path
AppleArtemisLegacySaveRoot(const SaveLocationRequest &request);
#endif

} // namespace aether::native_host
