#pragma once

#include <filesystem>

namespace aether::native_host {

#if defined(__APPLE__)
struct SaveLocationRequest;

// Resolves an authorized historical CMVS bank. The provider owns its active bank.
[[gnu::visibility("hidden")]] std::filesystem::path
AppleCmvsLegacySaveRoot(const SaveLocationRequest &request);
#endif

} // namespace aether::native_host
