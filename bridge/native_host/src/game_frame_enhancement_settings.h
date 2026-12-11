#pragma once

#include <nlohmann/json_fwd.hpp>

#include <string>
#include <vector>

namespace aether::native_host {

struct GameFrameEnhancementSettings {
    std::string kind;
    std::string mode;
    std::vector<std::string> custom_chain;

    bool Requested() const { return kind == "preset" || (kind == "custom" && !custom_chain.empty()); }
};

// Read the rendering object from a game directory or beside the selected entry file.
// A missing or unreadable object is represented as JSON null.
nlohmann::json ReadGameRenderingConfig(const char *path);

// The portable modes and stages match Godot's game_render_config.gd. An empty
// kind inherits the app setting. Only the fields selected by kind take effect.
GameFrameEnhancementSettings NormalizeGameFrameEnhancementSettings(const nlohmann::json &rendering);
GameFrameEnhancementSettings ReadGameFrameEnhancementSettings(const char *path);
GameFrameEnhancementSettings ResolveGameFrameEnhancementSettings(const char *path, const char *game_json,
                                                                  const char *app_json);
nlohmann::json GameRenderingSettingsJson(const char *path);
nlohmann::json FrameEnhancementCapabilitiesJson(bool (*supported)(const GameFrameEnhancementSettings &));

} // namespace aether::native_host
