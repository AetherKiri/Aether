#include "game_frame_enhancement_settings.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <cstddef>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string_view>
#include <utility>

namespace aether::native_host {
namespace {

constexpr auto kMaximumConfigSize = 1024u * 1024u;
constexpr auto kMaximumPreferenceSize = 8u * 1024u;
constexpr auto kMaximumChainSteps = 32u;
constexpr std::string_view kKinds[] = {"off", "preset", "custom"};
constexpr std::string_view kModes[] = {
    "chain_4k_max", "chain_lossless", "chain_ultra", "chain_detail",
    "chain_balanced", "chain_soft", "chain_light", "chain_basic",
};
constexpr std::string_view kStages[] = {
    "anime4k_upscale_s", "anime4k_upscale_l", "anime4k_upscale_vl",
    "anime4k_restore_s", "anime4k_restore_soft_s", "anime4k_restore_soft_m",
    "anime4k_restore_l", "anime4k_restore_vl",
    "fsr1_easu", "fsr1_rcas", "bicubic", "lanczos", "fxaa",
    "ravu_lite_r2", "cunny_2x4c", "nnedi3_nns16",
};

template <std::size_t Size>
bool Contains(const std::string_view (&choices)[Size], std::string_view value) {
    return std::find(std::begin(choices), std::end(choices), value) != std::end(choices);
}

std::string_view ReadString(const nlohmann::json &object, const char *key) {
    const auto value = object.find(key);
    return value != object.end() && value->is_string() ? value->get_ref<const std::string &>() : std::string_view{};
}

bool ValidChain(const nlohmann::json &chain) {
    return chain.is_array() && chain.size() <= kMaximumChainSteps &&
           std::all_of(chain.begin(), chain.end(), [](const nlohmann::json &stage) {
               return stage.is_string() && Contains(kStages, stage.get_ref<const std::string &>());
           });
}

GameFrameEnhancementSettings ParsePreference(const char *json) {
    const std::string_view bytes = json ? json : "";
    if (bytes.empty() || bytes.size() > kMaximumPreferenceSize) return {};
    return NormalizeGameFrameEnhancementSettings(nlohmann::json::parse(bytes, nullptr, false));
}

} // namespace

nlohmann::json ReadGameRenderingConfig(const char *path) {
    if (!path || !*path) return nullptr;
    namespace fs = std::filesystem;
    try {
        auto root = fs::u8path(path);
        const auto entry = fs::status(root);
        if (fs::is_regular_file(entry)) {
            root = root.parent_path();
        } else if (!fs::is_directory(entry)) {
            return nullptr;
        }

        const auto config = root / "aether_config.json";
        if (!fs::is_regular_file(config)) return nullptr;
        const auto size = fs::file_size(config);
        if (size > kMaximumConfigSize) return nullptr;
        std::ifstream input(config, std::ios::binary);
        std::string bytes(static_cast<std::size_t>(size), '\0');
        if (!input.read(bytes.data(), static_cast<std::streamsize>(bytes.size())) ||
            input.peek() != std::char_traits<char>::eof() ||
            input.bad() || bytes.find('\0') != bytes.npos) return nullptr;

        // The JSON parser accepts a leading UTF-8 BOM and rejects invalid UTF-8.
        auto document = nlohmann::json::parse(bytes, nullptr, false);
        if (!document.is_object()) return nullptr;
        const auto rendering = document.find("rendering");
        if (rendering != document.end() && rendering->is_object()) return std::move(*rendering);
    } catch (...) {
        // Rendering preferences never block a game launch.
    }
    return nullptr;
}

GameFrameEnhancementSettings NormalizeGameFrameEnhancementSettings(const nlohmann::json &rendering) {
    GameFrameEnhancementSettings settings;
    const auto kind = ReadString(rendering, "frame_enhancement_kind");
    if (Contains(kKinds, kind)) settings.kind = kind;
    const auto mode = ReadString(rendering, "frame_enhancement_mode");
    settings.mode = Contains(kModes, mode) ? mode : "chain_soft";

    const auto chain = rendering.find("frame_enhancement_custom_chain");
    if (chain != rendering.end() && ValidChain(*chain)) {
        settings.custom_chain = chain->get<std::vector<std::string>>();
    } else {
        settings.custom_chain = {"anime4k_upscale_s", "bicubic", "anime4k_restore_soft_s"};
    }
    return settings;
}

GameFrameEnhancementSettings ReadGameFrameEnhancementSettings(const char *path) {
    return NormalizeGameFrameEnhancementSettings(ReadGameRenderingConfig(path));
}

GameFrameEnhancementSettings ResolveGameFrameEnhancementSettings(const char *path, const char *game_json,
                                                                  const char *app_json) {
    auto game = ParsePreference(game_json);
    if (!game.kind.empty()) return game;
    auto portable = ReadGameFrameEnhancementSettings(path);
    if (!portable.kind.empty()) return portable;
    auto app = ParsePreference(app_json);
    if (app.kind.empty()) app.kind = "off";
    return app;
}

nlohmann::json FrameEnhancementCapabilitiesJson(bool (*supported)(const GameFrameEnhancementSettings &)) {
    auto presets = nlohmann::json::array();
    auto stages = nlohmann::json::array();
    if (supported) {
        for (const auto id : kModes) {
            if (supported({"preset", std::string(id), {}})) presets.push_back(id);
        }
        for (const auto id : kStages) {
            if (supported({"custom", {}, {std::string(id)}})) stages.push_back(id);
        }
    }
    return {{"presets", std::move(presets)}, {"stages", std::move(stages)}};
}

} // namespace aether::native_host
