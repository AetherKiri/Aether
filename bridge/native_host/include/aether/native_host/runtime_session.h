#pragma once

#include "engine_api.h"

#if defined(__APPLE__)
#include <filesystem>
#endif
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

namespace aether::native_host {

struct LaunchEnvironment;
struct LaunchRequest;
struct LaunchRoute;
class ArtemisMetalFragments;
class ProviderMovieSession;

// Resolve an actual native open, allowing an interrupted AliceSoft MOD transaction
// to finish restoring the selected title before the provider reads its assets.
LaunchRoute ResolvePlaybackLaunch(const LaunchEnvironment &environment, const LaunchRequest &request,
                                  std::string &error);

// Register linked Providers once and report the IDs available to this host.
const std::vector<std::string> &RegisterProviders();
bool SupportsRuntime(std::string_view runtime);
bool UseNativeSession(std::string_view runtime, std::string_view selection, bool prerelease);
bool RuntimeRequestedExit(std::string_view message);
inline bool RuntimeUsesArtemis(engine_handle_t engine, std::string_view runtime) {
    if (runtime == "artemis") return true;
    if (runtime != "kirikiri") return false;
    // Mixed XP3/PFS imports can retain the generic route even after the
    // dispatcher selects the Artemis provider.
    char renderer[4096]{};
    constexpr std::string_view prefix = "Artemis CPU RGBA compositor (PNG/JPEG)";
    return engine_get_renderer_info(engine, renderer, sizeof(renderer)) == ENGINE_RESULT_OK &&
           std::string_view(renderer, prefix.size()) == prefix;
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root);
engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root, std::string_view app_storage);
engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root, std::string_view app_storage,
                                          const char *managed_library, const char *prior_game_root);
// Use the exact engine open path in route.entry to resolve automatic dispatch.
engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, const LaunchRoute &route,
                                          const char *config_root, std::string_view app_storage,
                                          std::string_view kirikiri_plugin_load_mode,
                                          const char *managed_library = nullptr, const char *prior_game_root = nullptr);
engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, const LaunchRoute &route,
                                          const char *config_root, std::string_view app_storage,
                                          std::string_view kirikiri_plugin_load_mode,
                                          const char *managed_library, const char *prior_game_root,
                                          const char *bundled_font);
std::string RuntimeWritablePath(const LaunchRoute &route, std::string_view app_storage);
std::string RuntimeWritablePath(const LaunchRoute &route, std::string_view app_storage,
                                const char *managed_library, const char *prior_game_root = nullptr);
// Some providers write in the game directory and accept an empty legacy root.
// An absent result means the game save location is unavailable.
std::optional<std::string> ResolvePlaybackWritablePath(const LaunchRoute &route,
    std::string_view app_storage, const char *managed_library = nullptr, const char *prior_game_root = nullptr);
#if defined(__APPLE__)
// A nonempty result supplies RFVP's app-owned input bank for this startup.
// The caller removes the scratch directory after the startup has ended.
std::filesystem::path StageRfvpSavesForPlayback(const LaunchRoute &route,
    const std::filesystem::path &config_root, const std::filesystem::path &app_storage,
    const std::filesystem::path &cache_path, const std::filesystem::path &managed_library = {},
    const std::filesystem::path &prior_game_root = {});
#endif

// Owns an engine ABI handle. One native host session may be active in the
// process at a time. The caller serializes operations on this session, and
// uses the borrowed handle with the existing engine API until Close().
class RuntimeSession final {
public:
    RuntimeSession() = default;
    ~RuntimeSession();

    RuntimeSession(const RuntimeSession &) = delete;
    RuntimeSession &operator=(const RuntimeSession &) = delete;

    engine_result_t Create(const engine_create_desc_t &description);
    engine_result_t Create(const engine_create_desc_t &description, std::string_view runtime);
    // Select using the exact entry before opening. The return value describes
    // dispatch even when the selected Artemis session will render on the CPU.
    bool PrepareArtemisMetal(std::string_view engine_option, const char *entry);
    bool ArtemisMetalEnabled() const { return artemis_metal_; }
    void SetProviderMoviesPaused(bool paused);
    engine_result_t Close();
    engine_handle_t handle() const { return handle_; }

private:
    struct ProviderMovieSessionDeleter {
        void operator()(ProviderMovieSession *movies) const;
    };

    engine_handle_t handle_ = nullptr;
    std::shared_ptr<ArtemisMetalFragments> artemis_fragments_;
    std::unique_ptr<ProviderMovieSession, ProviderMovieSessionDeleter> softpal_movies_;
    bool artemis_metal_ = false;
};

} // namespace aether::native_host
