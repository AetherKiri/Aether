#pragma once

#include <filesystem>

namespace aether::native_host {

// Resolves the historical Godot data directory inside the authorized Apple app storage.
[[gnu::visibility("hidden")]] std::filesystem::path
AppleGodotUserRoot(const std::filesystem::path &user_root);

} // namespace aether::native_host
