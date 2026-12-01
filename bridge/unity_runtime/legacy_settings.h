#pragma once
#include <filesystem>
#include <string_view>

namespace aether::unity {
// Change the first renderer in a private copy of a format-17 player data file.
void SelectLegacyMetal(const std::filesystem::path &managers, std::string_view player_version);
}
