#pragma once

#include "aether/game_detection.h"

#include <filesystem>
#include <optional>

namespace aether::native_host {

inline bool IsVisualArtsLegacyRuntime(std::string_view id) {
    return id == "avg32" || id == "reallive" || id == "uk2";
}

inline bool VisualArtsHasTextInput(std::string_view id) {
    return id == "avg32" || id == "reallive";
}

enum class LaunchSource { Library, Direct, Probe, Flash };
enum class HostPreference { Automatic, Native, Legacy };
enum class LaunchHost { None, Native, Legacy, Dedicated };
enum class ProviderStatus { NotApplicable, Deferred, Registered, Missing };
enum class LaunchReason {
    None,
    StableChannel,
    LegacyRequested,
    NativeUnavailable,
    ProviderMissing,
    PlayerUnavailable,
    EmptyPath,
    UnsupportedEntry,
    EntryOutsideGame,
    EntryMissing,
    InvalidProject,
    UnsupportedGame,
};

struct LaunchRequest {
    LaunchSource source = LaunchSource::Library;
    std::string path;
    std::string selected_file;
    std::string startup_script;
    HostPreference host = HostPreference::Automatic;
    bool prerelease = false;
    std::string previous_runtime;
    std::string qlie_startup_script;
};

struct LaunchCapabilities {
    std::vector<std::string> providers;
    std::vector<std::string> native_sessions;
    std::vector<std::string> dedicated_players;
    bool common_player = false;
    bool tyrano_asar = true;
};

// Adapter hooks for a legacy detector or a virtual filesystem. With no
// overrides the router uses the shared detector and ordinary path semantics.
struct LaunchEnvironment {
    const game_detection::Files &files;
    const LaunchCapabilities &capabilities;
    std::function<game_detection::Result(const std::string &root)> inspect;
    std::function<std::string(const std::string &path, const std::string &runtime)> special_entry;
    std::function<std::string(const std::string &path)> globalize;
};

struct LaunchRoute {
    std::string detected_runtime;
    std::string runtime;
    std::string engine_option;
    std::string player;
    std::string root;
    // Dedicated project entries are relative to root.
    std::string entry;
    std::string startup_script;
    ProviderStatus provider = ProviderStatus::NotApplicable;
    HostPreference requested_host = HostPreference::Automatic;
    bool native_requested = false;
    LaunchHost host = LaunchHost::None;
    LaunchReason reason = LaunchReason::None;
    std::string error_entry;
};

struct GameImportInfo {
    // Default library name when the frontend has no title metadata.
    std::string title;
    game_detection::Result metadata;
    // Relative entry for a library directory. The detector's unfiltered
    // hint, including dedicated player hints, is kept in metadata.
    std::string launch_file;
    LaunchRoute route;
};

struct LaunchFileOptions {
    bool can_select = false;
    std::vector<std::string> suggestions;
    bool can_set_startup_script = false;
};

struct LaunchFileSelection {
    LaunchReason reason = LaunchReason::None;
    std::string relative;
};

std::string NormalizeQlieStartupScript(std::string_view script);
LaunchFileOptions GameLaunchFileOptions(const LaunchEnvironment &environment, const std::string &root);
LaunchFileSelection ValidateGameLaunchFile(const game_detection::Files &files, const std::string &root,
                                           const std::string &selected_path);
// Archive filenames that identify a card for a game launched from its directory.
bool HasDirectoryArchiveExtension(const game_detection::Files &files, std::string_view path);

std::vector<std::string> RegisteredLaunchProviders();
LaunchRoute ResolveLaunch(const LaunchEnvironment &environment, const LaunchRequest &request);
// Resolve the save identity of an automatic launch after the host chose its
// actual entry. Artemis can own a KiriKiri-labelled library directory.
std::string ResolveSaveRuntime(std::string_view library_runtime, std::string_view actual_launch_path);
struct AutomaticSaveSyncRoute {
    std::string path;
    std::string game;
    std::string bank;
};

// Use the actual dispatcher path. The optional reader is linked by hosts that
// have Artemis save storage. An empty path leaves the game playable without sync.
using ArtemisSaveDirectoryReader = std::filesystem::path (*)(const std::filesystem::path &);
AutomaticSaveSyncRoute ResolveAutomaticSaveSyncRoute(
    std::string_view game_root, std::string_view runtime, std::string_view launch_entry,
    std::string_view engine_option, ArtemisSaveDirectoryReader artemis_bank = nullptr);
// An existing game directory or supported entry can be imported regardless
// of whether its player is available in the current build.
std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &path);
std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &path, const std::string &previous_runtime);
std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &path, const std::string &previous_runtime,
                                               const std::string &qlie_startup_script);
// The provider appends its game identity below this path. An empty result
// leaves the writable directory to the platform's application storage.
std::string LocalGameWritablePath(const LaunchRoute &route);
const char *HostPreferenceName(HostPreference host);
const char *LaunchHostName(LaunchHost host);
const char *ProviderStatusName(ProviderStatus status);
const char *LaunchReasonName(LaunchReason reason);

} // namespace aether::native_host
