#include "aether/native_host/game_render_settings.h"
#include "aether/native_host/frame_output.h"
#include "game_frame_enhancement_settings.h"

#include <nlohmann/json.hpp>

#include <cstdlib>
#include <cstring>
#include <string_view>

namespace {
std::string_view ReadString(const nlohmann::json &object, const char *key) {
    const auto value = object.find(key);
    return value != object.end() && value->is_string() ? value->get_ref<const std::string &>() : std::string_view{};
}

const char *CanonicalOutputResolution(std::string_view name) {
    constexpr const char *presets[] = {"original", "1080p", "2k", "4k"};
    for (const auto *preset : presets) {
        if (name == preset) return preset;
    }
    return nullptr;
}
aether_game_render_settings ReadPresentation(const nlohmann::json &rendering) {
    if (!rendering.is_object()) return {};
    aether_game_render_settings settings{};
    const auto scaling = ReadString(rendering, "upscale_algorithm");
    if (scaling == "nearest") settings.scaling = "nearest";
    if (scaling == "linear" || scaling == "smooth") settings.scaling = "linear";
    if (scaling == "bicubic") settings.scaling = "bicubic";
    if (scaling == "lanczos") settings.scaling = "lanczos";
    if (scaling == "metalfx_spatial") settings.scaling = "metalfx_spatial";
    settings.output_resolution = CanonicalOutputResolution(ReadString(rendering, "output_resolution"));
    return settings;
}
} // namespace

namespace aether::native_host {

nlohmann::json GameRenderingSettingsJson(const char *path) {
    const auto rendering = ReadGameRenderingConfig(path);
    const auto presentation = ReadPresentation(rendering);
    const auto enhancement = NormalizeGameFrameEnhancementSettings(rendering);
    auto result = nlohmann::json::object();
    if (presentation.scaling) result["scaling"] = presentation.scaling;
    if (presentation.output_resolution) result["outputResolution"] = presentation.output_resolution;
    if (!enhancement.kind.empty()) {
        result["frameEnhancement"] = {
            {"frame_enhancement_kind", enhancement.kind},
            {"frame_enhancement_mode", enhancement.mode},
            {"frame_enhancement_custom_chain", enhancement.custom_chain},
        };
    }
    return result;
}

} // namespace aether::native_host

extern "C" aether_game_render_settings aether_game_render_read_settings(const char *path) {
    return ReadPresentation(aether::native_host::ReadGameRenderingConfig(path));
}

extern "C" char *aether_game_render_read_settings_json(const char *path) {
    try {
        const auto json = aether::native_host::GameRenderingSettingsJson(path).dump();
        auto *result = static_cast<char *>(std::malloc(json.size() + 1));
        if (result) std::memcpy(result, json.c_str(), json.size() + 1);
        return result;
    } catch (...) {
        return nullptr;
    }
}

extern "C" void aether_game_render_free_json(char *json) {
    std::free(json);
}

extern "C" const char *aether_game_render_scaling(const char *path) {
    return aether_game_render_read_settings(path).scaling;
}

extern "C" uint32_t aether_game_render_sampling_flags(const char *override_mode, const char *file_mode,
                                                      const char *default_mode) {
    const char *choices[] = {override_mode, file_mode, default_mode};
    for (const auto *choice : choices) {
        const std::string_view mode = choice ? choice : "";
        if (mode == "nearest") return AETHER_FRAME_OUTPUT_NEAREST;
        if (mode == "linear") return 0;
        if (mode == "bicubic") return AETHER_FRAME_OUTPUT_BICUBIC;
        if (mode == "lanczos") return AETHER_FRAME_OUTPUT_LANCZOS;
        if (mode == "metalfx_spatial") return AETHER_FRAME_OUTPUT_METALFX_SPATIAL;
    }
    return 0;
}

extern "C" const char *aether_game_render_resolve_output_resolution(const char *override_mode, const char *file_mode,
                                                                    const char *default_mode) {
    const char *choices[] = {override_mode, file_mode, default_mode};
    for (const auto *choice : choices) {
        if (const auto *preset = CanonicalOutputResolution(choice ? choice : "")) return preset;
    }
    return "original";
}
