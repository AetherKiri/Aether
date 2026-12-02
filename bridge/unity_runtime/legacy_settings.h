#pragma once
#include <filesystem>
#include <string_view>

namespace aether::unity {
enum class LegacyRenderer { OpenGLES3 = 11, Metal = 16, OpenGLCore = 17 };
// Change the first renderer in a private copy of a format-17 player data file.
void SelectLegacyRenderer(const std::filesystem::path &managers, std::string_view player_version, LegacyRenderer renderer);
}
