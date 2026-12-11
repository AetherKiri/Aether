#include "game_import.h"

#include "aether/native_host/apple_game_cover.h"
#include "aether/native_host/apple_game_text.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/save_locations.h"
#include "aether/native_host/renpy_launch.h"

#include <nlohmann/json.hpp>

#include <cstdlib>
#include <cstring>

char *aether_ios_inspect_game(const char *path) {
    return aether_ios_inspect_library_game(path, nullptr);
}

char *aether_ios_inspect_library_game(const char *path, const char *previous_runtime) {
    return aether_ios_inspect_game_with_startup_script(path, previous_runtime, nullptr);
}

char *aether_ios_inspect_game_with_startup_script(
    const char *path, const char *previous_runtime, const char *qlie_startup_script) {
    if (!path) return nullptr;
    namespace routing = aether::native_host;
    try {
        const auto &sessions = routing::RegisterProviders();
        routing::LaunchCapabilities capabilities{
            routing::RegisteredLaunchProviders(), sessions,
#ifdef AETHER_FLUTTER_HAS_TYRANO
            {"tyranoscript"},
#else
            {},
#endif
            true, true};
#ifdef AETHER_FLUTTER_HAS_RENPY
        if (aether_renpy_flutter_available()) capabilities.dedicated_players.emplace_back("renpy");
#endif
        const routing::LaunchEnvironment environment{
            aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto info = routing::InspectGameImport(environment, path,
            previous_runtime ? previous_runtime : "", qlie_startup_script ? qlie_startup_script : "");
        if (!info) return nullptr;

        nlohmann::json result{
            {"title", info->title.empty() ? "Game" : info->title},
            {"runtime", info->metadata.engine},
            {"metadataSignals", info->metadata.signals},
            {"canPlay", info->route.host == routing::LaunchHost::Native ||
                        info->route.host == routing::LaunchHost::Dedicated},
            {"routeReason", routing::LaunchReasonName(info->route.reason)},
        };
        if (!info->launch_file.empty()) result["launchFile"] = info->launch_file;
        const auto json = result.dump();
        return strdup(json.c_str());
    } catch (...) {
        return nullptr;
    }
}

char *aether_ios_launch_file_options(const char *path) {
    if (!path) return nullptr;
    namespace routing = aether::native_host;
    try {
        const auto &sessions = routing::RegisterProviders();
        const routing::LaunchCapabilities capabilities{
            routing::RegisteredLaunchProviders(), sessions, {}, true};
        const routing::LaunchEnvironment environment{
            aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto options = routing::GameLaunchFileOptions(environment, path);
        const auto json = nlohmann::json{
            {"canSelect", options.can_select}, {"suggestions", options.suggestions},
            {"canSetStartupScript", options.can_set_startup_script}}.dump();
        return strdup(json.c_str());
    } catch (...) {
        return nullptr;
    }
}

char *aether_ios_validate_launch_file(const char *root, const char *selected_path) {
    if (!root || !selected_path) return nullptr;
    namespace routing = aether::native_host;
    try {
        const auto selected = routing::ValidateGameLaunchFile(aether::game_detection::DiskFiles(),
                                                              root, selected_path);
        const auto json = nlohmann::json{
            {"reason", routing::LaunchReasonName(selected.reason)}, {"launchFile", selected.relative}}.dump();
        return strdup(json.c_str());
    } catch (...) {
        return nullptr;
    }
}

int aether_ios_prepare_qlie_saves(const char *game, const char *storage, const char *managed_library) {
#if defined(AETHER_FLUTTER_IOS_SAVE_SYNC)
    if (!game || !storage || !managed_library) return 0;
    try {
        namespace fs = std::filesystem;
        return !aether::native_host::PrepareQlieSaveDirectory({
            fs::u8path(game), fs::u8path(storage), "qlie", {}, {}, {}, {}, fs::u8path(managed_library)}).empty();
    } catch (...) {
        return 0;
    }
#else
    return 0;
#endif
}

namespace {
char *CopyCover(const std::vector<uint8_t> &preview, size_t *length) {
    *length = 0;
    if (preview.empty()) return nullptr;
    auto *result = static_cast<char *>(std::malloc(preview.size()));
    if (!result) return nullptr;
    std::memcpy(result, preview.data(), preview.size());
    *length = preview.size();
    return result;
}
} // namespace

char *aether_ios_cover_preview(const char *root, int small, size_t *length) {
    if (!root || !length) return nullptr;
    try {
        return CopyCover(aether::native_host::AppleGameCoverPreview(root, small != 0), length);
    } catch (...) {
        return nullptr;
    }
}

char *aether_ios_read_cover_image(const char *path, size_t *length) {
    if (!path || !length) return nullptr;
    try {
        return CopyCover(aether::native_host::ReadAppleCoverImage(path), length);
    } catch (...) {
        return nullptr;
    }
}

const char *aether_ios_save_cover(const char *root, const void *png, size_t length) {
    using namespace aether::native_host;
    if (!root || !png || !length) return GameCoverStatusName(GameCoverStatus::InvalidImage);
    try {
        return GameCoverStatusName(StoreAppleGameCover(root, {static_cast<const char *>(png), length}));
    } catch (...) {
        return GameCoverStatusName(GameCoverStatus::FileError);
    }
}

const char *aether_ios_save_cover_image(const char *root, const void *image, size_t length,
                                       const char *source, const char *vndb_id) {
    using namespace aether::native_host;
    if (!root || !image || !length || !source) return GameCoverStatusName(GameCoverStatus::InvalidImage);
    try {
        return GameCoverStatusName(StoreAppleCoverImage(
            root, {static_cast<const char *>(image), length}, source, vndb_id ? vndb_id : ""));
    } catch (...) {
        return GameCoverStatusName(GameCoverStatus::FileError);
    }
}

const char *aether_ios_clear_cover(const char *root) {
    using namespace aether::native_host;
    if (!root) return GameCoverStatusName(GameCoverStatus::FileError);
    try {
        return GameCoverStatusName(ClearGameCover(root));
    } catch (...) {
        return GameCoverStatusName(GameCoverStatus::FileError);
    }
}

char *aether_ios_game_text(const char *root, const char *action, const char *value) {
    if (!root || !action) return nullptr;
    return strdup(aether::native_host::AppleGameText(root, action, value ? value : "").c_str());
}

char *aether_ios_game_text_for_runtime(
    const char *root, const char *runtime, const char *action, const char *value) {
    if (!root || !runtime || !action) return nullptr;
    return strdup(aether::native_host::AppleGameTextForRuntime(root, runtime, action, value ? value : "").c_str());
}

char *aether_ios_game_text_in_library(
    const char *root, const char *runtime, const char *action, const char *value, const char *storage) {
    if (!root || !runtime || !action || !storage) return nullptr;
    return strdup(aether::native_host::AppleGameTextInLibrary(root, runtime, action, value ? value : "", storage).c_str());
}

void aether_ios_free_import(char *result) {
    std::free(result);
}
