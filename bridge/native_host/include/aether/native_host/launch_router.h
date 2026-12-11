#pragma once

#include "aether/game_detection.h"

#include <optional>

namespace aether::native_host {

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
};

struct LaunchFileSelection {
    LaunchReason reason = LaunchReason::None;
    std::string relative;
};

LaunchFileOptions GameLaunchFileOptions(const LaunchEnvironment &environment, const std::string &root);
LaunchFileSelection ValidateGameLaunchFile(const game_detection::Files &files, const std::string &root,
                                           const std::string &selected_path);

std::vector<std::string> RegisteredLaunchProviders();
LaunchRoute ResolveLaunch(const LaunchEnvironment &environment, const LaunchRequest &request);
// An existing game directory or supported entry can be imported regardless
// of whether its player is available in the current build.
std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &path);
std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &path, const std::string &previous_runtime);
// The provider appends its game identity below this path. An empty result
// leaves the writable directory to the platform's application storage.
std::string LocalGameWritablePath(const LaunchRoute &route);
const char *HostPreferenceName(HostPreference host);
const char *LaunchHostName(LaunchHost host);
const char *ProviderStatusName(ProviderStatus status);
const char *LaunchReasonName(LaunchReason reason);

} // namespace aether::native_host
