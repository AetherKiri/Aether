#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_playback.h"

#include <emscripten/emscripten.h>
#include <nlohmann/json.hpp>

#include <algorithm>
#include <cctype>
#include <memory>
#include <string>
#include <string_view>
#include <vector>

namespace {
namespace routing = aether::native_host;
using nlohmann::json;

std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)>
    player{nullptr, aether_runtime_playback_destroy};
engine_frame_desc_t latest{};
std::string response;

std::vector<std::string> Providers() {
    std::vector<std::string> providers;
    const size_t count = aether_runtime_playback_provider_count();
    for (size_t i = 0; i < count; ++i) {
        providers.emplace_back(aether_runtime_playback_provider_at(i));
    }
    return providers;
}

const char* Respond(const json& value) {
    response = value.dump();
    return response.c_str();
}

const char* Open(const char* path, const char* app_storage, const char* font, const char* entry) {
    latest = {};
    if (!player) player.reset(aether_runtime_playback_create());
    if (!player) return Respond({{"error", "Could not create the playback session."}});
    const bool opened = aether_runtime_playback_open(player.get(), path, entry, app_storage, font);
    json result;
    aether_runtime_launch_info info{};
    if (aether_runtime_playback_launch_info(player.get(), &info)) {
        result["route"] = {{"runtime", info.runtime}, {"host", info.host}, {"reason", info.reason}};
    }
    if (!opened) result["error"] = aether_runtime_playback_error(player.get());
    return Respond(result);
}

bool IsXp3(std::string_view path) {
    if (path.size() < 4) return false;
    const auto suffix = path.substr(path.size() - 4);
    constexpr std::string_view xp3 = ".xp3";
    return std::equal(suffix.begin(), suffix.end(), xp3.begin(),
        [](unsigned char c, char lower) { return std::tolower(c) == lower; });
}
} // namespace

extern "C" {

EMSCRIPTEN_KEEPALIVE const char* aether_web_providers() {
    return Respond(Providers());
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_inspect(const char* path) {
    const auto& files = aether::game_detection::DiskFiles();
    if (!path) return Respond(nullptr);
    const auto sessions = Providers();
    const routing::LaunchCapabilities capabilities{
        routing::RegisteredLaunchProviders(), sessions, {}, true};
    const routing::LaunchEnvironment environment{files, capabilities, {}, {}, {}};
    const auto game = routing::InspectGameImport(environment, path);
    if (!game) return Respond(nullptr);
    return Respond({{"title", game->title},
                    {"runtime", game->metadata.engine},
                    {"metadataSignals", game->metadata.signals},
                    {"canPlay", game->route.host == routing::LaunchHost::Native},
                    {"routeReason", routing::LaunchReasonName(game->route.reason)}});
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_launch_file_options(const char* path) {
    const auto& files = aether::game_detection::DiskFiles();
    const auto sessions = Providers();
    const routing::LaunchCapabilities capabilities{
        routing::RegisteredLaunchProviders(), sessions, {}, true};
    const routing::LaunchEnvironment environment{files, capabilities, {}, {}, {}};
    std::vector<std::string> suggestions;
    if (path && files.DirectoryExists(path) &&
        std::find(sessions.begin(), sessions.end(), "kirikiri") != sessions.end()) {
        const auto game = routing::InspectGameImport(environment, path);
        if (game && game->metadata.engine == "kirikiri") {
            for (const auto& entry : files.List(path, false)) {
                if (!entry.directory && !entry.symlink && IsXp3(entry.name)) {
                    suggestions.push_back(entry.name);
                }
            }
            std::sort(suggestions.begin(), suggestions.end());
        }
    }
    return Respond({{"canSelect", !suggestions.empty()}, {"suggestions", suggestions}});
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_validate_launch_file(const char* path, const char* selected) {
    if (!path || !selected || *selected == '/' || *selected == '\\' || !IsXp3(selected)) {
        return Respond({{"reason", "unsupported_entry"}, {"launchFile", ""}});
    }
    const auto& files = aether::game_detection::DiskFiles();
    const auto selection = routing::ValidateGameLaunchFile(files, path, std::string(path) + "/" + selected);
    return Respond({{"reason", routing::LaunchReasonName(selection.reason)}, {"launchFile", selection.relative}});
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_open(
    const char* path, const char* app_storage, const char* font) {
    return Open(path, app_storage, font, nullptr);
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_open_selected(
    const char* path, const char* app_storage, const char* font, const char* entry) {
    return Open(path, app_storage, font, entry);
}

EMSCRIPTEN_KEEPALIVE void aether_web_close() {
    aether_runtime_playback_close(player.get());
    latest = {};
}

EMSCRIPTEN_KEEPALIVE int aether_web_tick() {
    return aether_runtime_playback_tick(player.get());
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_error() {
    return aether_runtime_playback_error(player.get());
}

EMSCRIPTEN_KEEPALIVE bool aether_web_pause(bool paused) {
    return aether_runtime_playback_set_paused(player.get(), paused);
}

EMSCRIPTEN_KEEPALIVE void aether_web_input(
    uint32_t type, int32_t key, uint32_t codepoint, double x, double y,
    double scroll, int32_t button, int32_t pointer, bool cancelled, int32_t modifiers) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = type;
    event.key_code = key;
    event.unicode_codepoint = codepoint;
    event.x = x;
    event.y = y;
    event.delta_y = scroll;
    event.button = button;
    event.pointer_id = pointer;
    event.modifiers = modifiers;
    if (cancelled) event.modifiers |= ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    aether_runtime_playback_input(player.get(), &event);
}

EMSCRIPTEN_KEEPALIVE const char* aether_web_poll_request() {
    aether_runtime_platform_request request{};
    if (!aether_runtime_playback_poll_platform_request(player.get(), &request)) {
        return Respond(nullptr);
    }
    return Respond({{"operation", request.operation}, {"argument", request.argument}});
}

EMSCRIPTEN_KEEPALIVE bool aether_web_submit_response(const char* operation, const char* argument) {
    return aether_runtime_playback_submit_platform_response(player.get(), operation, argument);
}

EMSCRIPTEN_KEEPALIVE const uint8_t* aether_web_frame() {
    engine_frame_desc_t frame{};
    const auto* bytes = aether_runtime_playback_read_frame(
        player.get(), latest.width ? &latest.frame_serial : nullptr, &frame);
    if (bytes) latest = frame;
    return bytes;
}

EMSCRIPTEN_KEEPALIVE uint32_t aether_web_width() { return latest.width; }
EMSCRIPTEN_KEEPALIVE uint32_t aether_web_height() { return latest.height; }
EMSCRIPTEN_KEEPALIVE uint32_t aether_web_stride() { return latest.stride_bytes; }

} // extern "C"
