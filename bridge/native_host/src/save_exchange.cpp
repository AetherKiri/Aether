#include "aether/native_host/save_exchange.h"

#include "aether/native_host/save_locations.h"
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) || defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES) || \
    defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_session.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
#include "aether/native_host/renpy_launch.h"
#include "tyrano_save_storage.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES) || defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
#include "save_bank_files.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
#include "aether/native_host/artemis_save_bank.h"
#endif
#include "aether/game_detection.h"

#include <nlohmann/json.hpp>

#include <cstdlib>
#include <cstring>

char *aether_save_exchange(const char *game_path, const char *user_root, const char *title, const char *runtime,
                          const char *launch_file, const char *archive_path, const char *backup_path) {
    return aether_save_exchange_with_library(game_path, user_root, title, runtime, launch_file,
                                              archive_path, backup_path, nullptr);
}

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) || defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES) || \
    defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
static aether::native_host::LaunchRoute ResolveSaveLaunch(const char *game_path, const char *runtime,
                                                         const std::string &selected_file) {
    using namespace aether::native_host;
    const auto &files = aether::game_detection::DiskFiles();
    // A save action may start in a cold library before any game was opened.
    const auto &sessions = RegisterProviders();
    const LaunchCapabilities capabilities{RegisteredLaunchProviders(), sessions, {}, true};
    const LaunchEnvironment environment{files, capabilities, {}, {}, {}};
    LaunchRequest request;
    request.path = game_path;
    request.source = files.FileExists(game_path) ? LaunchSource::Direct : LaunchSource::Library;
    request.selected_file = selected_file;
    request.host = HostPreference::Native;
    request.previous_runtime = runtime;
    return ResolveLaunch(environment, request);
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
static bool VisualArtsSaveRuntime(std::string_view runtime) {
    return runtime == "siglus" || aether::native_host::IsVisualArtsLegacyRuntime(runtime);
}
#endif

static char *ExchangeReport(const aether::native_host::SaveArchiveResult &report) {
    return strdup(nlohmann::json{
        {"error", report.error}, {"count", report.count}, {"bytes", report.bytes}, {"backedUp", report.backed_up},
    }.dump().c_str());
}

static char *ExchangeSaves(const char *game_path, const char *user_root, const char *title,
                           const char *runtime, const char *launch_file, const char *archive_path,
                           const char *backup_path, const char *managed_library, const char *prior_game_root) {
    namespace fs = std::filesystem;
    using namespace aether::native_host;
    if (!game_path || !user_root || !title || !runtime || !archive_path) return nullptr;
    try {
        auto root = fs::u8path(game_path);
        std::string selected(launch_file ? launch_file : "");
        const auto &files = aether::game_detection::DiskFiles();
        if (files.FileExists(game_path)) {
            if (selected.empty()) selected = root.filename().u8string();
            root = root.parent_path();
        }
        std::string save_runtime(runtime);
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) || defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
        bool inspect_launch = false;
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
        const bool automatic_library = save_runtime == "kirikiri" && selected.empty() &&
                                       files.DirectoryExists(game_path);
        inspect_launch = automatic_library;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
        inspect_launch = inspect_launch || save_runtime == "kirikiri" || VisualArtsSaveRuntime(save_runtime);
#endif
        if (inspect_launch) {
            const auto route = ResolveSaveLaunch(game_path, runtime, selected);
            if (route.host == LaunchHost::Native) {
#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
                if (VisualArtsSaveRuntime(route.runtime) && route.provider == ProviderStatus::Registered) {
                    const auto active_root = fs::u8path(route.root).lexically_normal();
                    if (!SafeBankBelow(root.lexically_normal(), active_root)) return ExchangeReport({"unsafe_path"});
                    root = active_root;
                    save_runtime = route.runtime;
                }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
                if (automatic_library && route.engine_option == "auto") {
                    save_runtime = ResolveSaveRuntime(runtime, route.entry);
                }
#endif
            }
        }
#endif
        const char *encoding = std::getenv("AETHERKIRI_RFVP_ENCODING");
        const SaveLocationRequest request{root, fs::u8path(user_root), save_runtime, selected, {}, {},
                                          encoding ? encoding : "",
                                          managed_library ? fs::u8path(managed_library) : fs::path{},
                                          prior_game_root ? fs::u8path(prior_game_root) : fs::path{}};
        const auto archive = fs::u8path(archive_path);
        const auto report = backup_path ?
            RestoreGameSaveArchive(title, request, archive, fs::u8path(backup_path)) :
            ExportGameSaveArchive(title, request, archive);
        return ExchangeReport(report);
    } catch (...) {
        return nullptr;
    }
}

char *aether_save_exchange_with_library(const char *game_path, const char *user_root, const char *title,
                                       const char *runtime, const char *launch_file, const char *archive_path,
                                       const char *backup_path, const char *managed_library) {
    return ExchangeSaves(game_path, user_root, title, runtime, launch_file, archive_path, backup_path,
                         managed_library, nullptr);
}

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
char *aether_save_exchange_ios_game(const char *game_path, const char *user_root, const char *title,
                                   const char *runtime, const char *launch_file, const char *archive_path,
                                   const char *backup_path, const char *managed_library, const char *prior_game_root) {
    return ExchangeSaves(game_path, user_root, title, runtime, launch_file, archive_path, backup_path,
                         managed_library, prior_game_root);
}

char *aether_save_sync_route_ios_game(const char *game_path, const char *runtime, const char *launch_file) {
    using namespace aether::native_host;
    if (!game_path || !runtime || !*runtime) return nullptr;
    try {
        const auto launch = ResolveSaveLaunch(game_path, runtime, launch_file ? launch_file : "");
        if (launch.host != LaunchHost::Native) return nullptr;
        const auto root = aether::game_detection::DiskFiles().FileExists(game_path) ? launch.root : game_path;
        ArtemisSaveDirectoryReader reader = nullptr;
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
        reader = &ArtemisAutomaticSaveDirectory;
#endif
        const auto route = ResolveAutomaticSaveSyncRoute(root, launch.runtime, launch.entry,
                                                        launch.engine_option, reader);
        if (route.path.empty()) return nullptr;
        return strdup(nlohmann::json{{"path", route.path}, {"game", route.game}, {"bank", route.bank}}.dump().c_str());
    } catch (...) {
        return nullptr;
    }
}

char *aether_save_sync_route_ios_dedicated_game(const char *game_path, const char *user_root,
                                                const char *runtime) {
    namespace fs = std::filesystem;
    using namespace aether::native_host;
    if (!game_path || !user_root || !runtime) return nullptr;
    try {
        const auto unavailable = [](const char *reason) {
            return strdup(nlohmann::json{{"reason", reason}}.dump().c_str());
        };
        const bool tyrano = std::string_view(runtime) == "tyranoscript";
        if (!tyrano && std::string_view(runtime) != "renpy") return unavailable("unsupported_runtime");

        auto game = fs::u8path(game_path).lexically_normal();
        if (!game.has_filename() && game.has_relative_path()) game = game.parent_path();
        const auto user = fs::u8path(user_root);
        std::error_code error;
        if (!game.is_absolute() || !fs::is_directory(fs::symlink_status(game, error)) || error) {
            return unavailable("invalid_project");
        }
        if (!user.is_absolute()) return unavailable("save_location_unavailable");

        // Flutter's archive-enabled Apple host always builds its WebKit player.
        // Ren'Py also needs the SDK, resources and frameworks in the actual bundle.
        const bool available = tyrano || aether_renpy_flutter_available();
        const LaunchCapabilities capabilities{{}, {}, available ? std::vector<std::string>{runtime}
                                                                : std::vector<std::string>{}, false};
        const LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto launch = ResolveLaunch(environment, {LaunchSource::Library, game.u8string()});
        if (launch.player != runtime) return unavailable("invalid_project");
        if (launch.host != LaunchHost::Dedicated) return unavailable(LaunchReasonName(launch.reason));

        // Match the dedicated launchers' authorized directory and entry checks.
        const auto root = fs::canonical(game, error);
        if (error) return unavailable("invalid_project");
        const auto entry = fs::canonical(game / fs::u8path(launch.entry), error);
        if (error || !Within(root, entry) ||
            !(tyrano ? fs::is_regular_file(entry, error) : fs::is_directory(entry, error)) || error) {
            return unavailable("invalid_project");
        }

        // The same restore target is used by dedicated playback preparation.
        // An established Ren'Py Preview bank is outside portable sync even
        // when the game folder itself has become writable.
        const auto locations = ResolveSaveLocations({game, user, runtime});
        if (!locations.restore_error.empty()) return unavailable(locations.restore_error.c_str());
        const auto selected = locations.for_restore.find("main");
        const auto portable = game / "savedata";
        const auto storage = tyrano ? portable / "tyranoscript" : portable;
        if (selected == locations.for_restore.end() || selected->second.root != storage ||
            !CanWriteSaveBank(game, storage)) {
            return unavailable("save_location_unavailable");
        }
        if (tyrano) {
            const auto file = fs::symlink_status(storage / kTyranoStorage, error);
            if (error != std::errc::no_such_file_or_directory && (error || !fs::is_regular_file(file))) {
                return unavailable("unsafe_path");
            }
        }
        const auto route = ResolveAutomaticSaveSyncRoute(game.u8string(), runtime, entry.u8string(), {});
        if (route.path.empty()) return unavailable("unsafe_path");
        return strdup(nlohmann::json{{"path", route.path}, {"game", route.game},
                                    {"bank", route.bank}}.dump().c_str());
    } catch (...) {
        return nullptr;
    }
}

#endif

void aether_save_exchange_free(char *result) {
    std::free(result);
}
