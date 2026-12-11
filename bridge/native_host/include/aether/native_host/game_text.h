#pragma once

#include <filesystem>
#include <string>
#include <string_view>

namespace aether::native_host {

// The host holds its file grants for the duration of the operation.
// The reply contains capabilities and settings, a preview path, or an error code.
std::string GameText(const std::string &path, const std::string &runtime,
                     std::string_view action, const std::string &value = {},
                     bool (*validate_font)(std::string_view) = nullptr);

// A user-authorized transfer is stored in app storage, including for read-only games.
std::string GameTextInLibrary(const std::string &path, const std::string &runtime,
                              std::string_view action, const std::string &value,
                              const std::filesystem::path &storage,
                              bool (*validate_font)(std::string_view) = nullptr);
std::string ReadGameTextFallback(const std::filesystem::path &storage,
                                 const std::filesystem::path &game, const std::string &runtime);

} // namespace aether::native_host
