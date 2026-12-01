#pragma once
#include <filesystem>

namespace aether::unity {
// Extract into a new, private directory. Throws on malformed or unsupported player data.
void UnpackPlayerData(const std::filesystem::path &bundle, const std::filesystem::path &destination);
}
