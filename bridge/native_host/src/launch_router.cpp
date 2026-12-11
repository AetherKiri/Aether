#include "aether/native_host/launch_router.h"

#include "path_utils.h"
#include "save_bank_files.h"
#include "visualarts_save_storage.h"
#include "engine_runtime_auto.h"
#include "engine_runtime_provider.h"

#include <algorithm>
#include <filesystem>
#include <utility>

namespace aether::native_host {
namespace {
namespace detection = game_detection;
using namespace detection::paths;

bool Includes(const std::vector<std::string> &items, const std::string &value) {
    return std::find(items.begin(), items.end(), value) != items.end();
}

bool DirectoryRuntime(std::string_view runtime) {
    constexpr std::string_view directory_runtimes[] = {
        "advhd", "unity", "renpy", "artemis", "exhibit", "bgi", "escude", "entisgls",
        "catsystem2", "mages", "n2system", "minori", "cmvs", "onscripter",
        "yuris", "siglus", "nexas", "softpal", "tyranoscript", "wa2", "xsystem4",
        "xsystem35", "system3", "systemc", "systemnnn", "kaguya", "majiro", "qlie",
    };
    return IsVisualArtsLegacyRuntime(runtime) ||
           std::find(std::begin(directory_runtimes), std::end(directory_runtimes), runtime)
               != std::end(directory_runtimes);
}

std::string Slashes(std::string path) {
    std::replace(path.begin(), path.end(), '\\', '/');
    return path;
}

bool SupportedFile(const detection::Files &files, std::string_view path) {
    const auto extension = files.Lower(Extension(path));
    return extension == "exe" || extension == "xp3" || extension == "hcb";
}

bool AbsolutePath(std::string_view path) {
    return !path.empty() && (path.front() == '/' || path.find(":/") != path.npos);
}

std::string RelativeEntry(const detection::Files &files, const std::string &raw) {
    const auto path = Slashes(raw);
    if (Trim(path).empty() || AbsolutePath(path)) {
        return {};
    }
    std::vector<std::string_view> components;
    std::string_view rest = path;
    while (!rest.empty()) {
        const auto slash = rest.find('/');
        const auto component = rest.substr(0, slash);
        if (component == "..") {
            if (components.empty()) return {};
            components.pop_back();
        } else if (!component.empty() && component != ".") {
            components.push_back(component);
        }
        if (slash == rest.npos) break;
        rest.remove_prefix(slash + 1);
    }
    std::string relative;
    for (const auto component : components) {
        relative = Join(relative, component);
    }
    return SupportedFile(files, relative) ? relative : std::string{};
}

std::string Root(const detection::Files &files, const std::string &path) {
    return files.FileExists(path) ? Parent(path) : path;
}

detection::Result Inspect(const LaunchEnvironment &environment, const std::string &path) {
    if (environment.inspect) return environment.inspect(path);
    auto result = detection::Inspect(environment.files, path);
    detection::ApplyProviderProbes(result, environment.globalize ? environment.globalize(result.root) : result.root);
    return result;
}

bool KeepPreviousRuntime(const LaunchEnvironment &environment, const detection::Result &metadata,
                         const std::string &previous_runtime) {
    // A disabled VisualArts provider cannot disambiguate its Gameexe.ini
    // from the Siglus fallback. Siglus's package names are stronger evidence.
    if (IsVisualArtsLegacyRuntime(previous_runtime) && metadata.engine == "siglus" &&
        Includes(metadata.signals, "siglus-marker") &&
        !Includes(environment.capabilities.providers, previous_runtime)) {
        const auto entries = environment.files.List(metadata.root, false);
        return std::none_of(entries.begin(), entries.end(), [&](const auto &entry) {
            if (entry.directory) return false;
            const auto name = environment.files.Lower(entry.name);
            return name == "gameexe.dat" || name == "gameexezh.dat" ||
                   name == "scene.pck" || name == "scenezh.pck";
        });
    }
    return DirectoryRuntime(previous_runtime) && metadata.engine == "kirikiri" &&
           Includes(metadata.signals, "kirikiri-xp3-or-default") &&
           !Includes(environment.capabilities.native_sessions, previous_runtime);
}

constexpr std::string_view kXp3Signature = "XP3\r\n \n\x1a\x8b\x67\x01";

bool HasEmbeddedXp3(detection::File &file) {
    if (file.Read(0, kXp3Signature.size()) == kXp3Signature) return true;
    if (file.Read(0, 2) != "MZ") return false;

    // Bound executables store the XP3 signature on a 16-byte boundary.
    constexpr uint64_t chunk_size = 256 * 1024;
    for (uint64_t offset = 16, size = file.Size(); offset < size; offset += chunk_size) {
        const auto bytes = file.Read(offset, static_cast<size_t>(std::min(chunk_size, size - offset)));
        if (bytes.empty()) break;
        for (auto pos = bytes.find(kXp3Signature); pos != bytes.npos; pos = bytes.find(kXp3Signature, pos + 1)) {
            if (pos % 16 == 0) return true;
        }
    }
    return false;
}

bool HasKirikiriProject(const detection::Files &files, const LaunchRoute &route) {
    const bool file_entry = files.FileExists(route.entry);
    if (file_entry) {
        const auto extension = files.Lower(Extension(route.entry));
        // The storage layer also accepts explicitly selected archives.
        if (extension == "xp3" || extension == "zip" || extension == "7z" || extension == "tar") return true;
    }

    const auto entries = files.List(route.root, true);
    for (const auto &entry : entries) {
        if (entry.directory) continue;
        const auto name = files.Lower(entry.name);
        if (name == "startup.tjs" || Extension(name) == "xp3") return true;
    }
    for (const auto &entry : files.List(Join(route.root, "data"), false)) {
        if (!entry.directory && files.Lower(entry.name) == "startup.tjs") return true;
    }

    if (file_entry) {
        if (auto file = files.Open(route.entry); file && HasEmbeddedXp3(*file)) return true;
    }
    // KiriKiri also reads renamed XP3 archives and 7z repacks.
    constexpr std::string_view seven_zip_signature = "7z\xbc\xaf\x27\x1c";
    for (const auto &entry : entries) {
        if (entry.directory) continue;
        const auto path = Join(route.root, entry.name);
        if (!files.FileExists(path)) continue;
        const auto file = files.Open(path);
        if (!file) continue;
        const auto header = file->Read(0, kXp3Signature.size());
        if (header == kXp3Signature) return true;
        const auto extension = files.Lower(Extension(entry.name));
        if ((extension == "bin" || extension == "dat") &&
            header.compare(0, seven_zip_signature.size(), seven_zip_signature) == 0) return true;
    }
    return false;
}

bool HasAutomaticProvider(const LaunchEnvironment &environment, const std::string &entry) {
    const auto path = environment.globalize ? environment.globalize(entry) : entry;
    return std::any_of(environment.capabilities.providers.begin(), environment.capabilities.providers.end(),
                       [&](const auto &provider) {
        // Match engine-level auto dispatch's positive probe threshold.
        return provider != "kirikiri" && engine_probe_runtime_provider(provider.c_str(), path.c_str()) > 0;
    });
}

std::string StartupScript(const LaunchEnvironment &environment, const LaunchRequest &request,
                          const LaunchRoute &route, const std::string &relative) {
    if (route.runtime == "qlie") {
        return NormalizeQlieStartupScript(request.qlie_startup_script.empty()
            ? request.startup_script : request.qlie_startup_script);
    }
    std::string script = Slashes(std::string{Trim(request.startup_script)});
    if (request.source != LaunchSource::Probe && script.empty() &&
        (route.runtime == "entisgls" || route.runtime == "majiro")) {
        script = relative;
    }
    if (!script.empty()) {
        return AbsolutePath(script) ? script : Join(route.entry, script);
    }
    if (request.source == LaunchSource::Probe || route.runtime != "yuris") return {};
    constexpr std::string_view candidates[] = {
        "data/script/UserScript/SCENARIO_START.txt", "data/script/UserScript/SCENARIO_START.yst",
        "data/script/userscript/SCENARIO_START.txt", "data/script/userscript/SCENARIO_START.yst",
        "data/script/UserScript/start.txt", "data/script/UserScript/start.yst",
        "data/script/userscript/start.txt", "data/script/userscript/start.yst",
    };
    for (const auto candidate : candidates) {
        auto path = Join(route.entry, candidate);
        if (environment.files.FileExists(path)) return path;
    }
    return {};
}

LaunchRoute DedicatedRoute(const LaunchEnvironment &environment, LaunchRoute route,
                           const LaunchRequest &request, const std::string &path) {
    route.player = route.runtime;
    const auto globalize = [&](const std::string &value) {
        return environment.globalize ? environment.globalize(value) : value;
    };
    if (route.runtime == "flash") {
        route.entry = globalize(path);
        route.root = Parent(route.entry);
    } else {
        route.root = globalize(route.root);
        if (route.runtime == "unity") {
            route.entry = detection::UnityDirectory(environment.files, route.root, path);
        } else if (route.runtime == "godot") {
            const auto &preferred = environment.files.FileExists(path) ? path : request.selected_file;
            route.entry = detection::GodotPackEntry(environment.files, route.root, preferred);
        } else if (environment.special_entry) {
            route.entry = environment.special_entry(route.root, route.runtime);
        } else if (route.runtime == "renpy") {
            route.entry = detection::RenpyDirectory(environment.files, route.root);
        } else {
            route.entry = detection::TyranoEntry(environment.files, route.root);
        }
        if (route.entry.empty()) {
            route.reason = LaunchReason::InvalidProject;
            return route;
        }
    }
    if (!Includes(environment.capabilities.dedicated_players, route.player) ||
        (route.player == "tyranoscript" && !environment.capabilities.tyrano_asar &&
         Extension(route.entry) == "asar")) {
        route.reason = LaunchReason::PlayerUnavailable;
    } else {
        route.host = LaunchHost::Dedicated;
    }
    return route;
}
} // namespace

std::string NormalizeQlieStartupScript(std::string_view script) {
    auto path = Slashes(std::string{Trim(script)});
    if (path.empty() || path.find(':') != path.npos || path.find('\0') != path.npos) return {};
    std::string_view remaining = path;
    for (;;) {
        const auto slash = remaining.find('/');
        const auto component = remaining.substr(0, slash);
        if (component.empty() || component == "." || component == "..") return {};
        if (slash == remaining.npos) return path;
        remaining.remove_prefix(slash + 1);
    }
}

LaunchFileOptions GameLaunchFileOptions(const LaunchEnvironment &environment, const std::string &root) {
    if (!environment.files.DirectoryExists(root)) return {};
    const auto runtime = Inspect(environment, root).engine;
    if (runtime == "onscripter" || runtime == "n2system" || runtime == "xsystem4" ||
        runtime == "xsystem35" || runtime == "system3" || runtime == "tyranoscript" ||
        IsVisualArtsLegacyRuntime(runtime)) {
        return {};
    }
    if (runtime == "qlie") return {false, {}, true};
    if (runtime == "rfvp") return {true, detection::HcbEntries(environment.files, root)};
    return {true, {}};
}

LaunchFileSelection ValidateGameLaunchFile(const detection::Files &files, const std::string &root,
                                           const std::string &selected_path) {
    const auto normalize = [](const std::string &path) {
        return std::filesystem::u8path(Slashes(path)).lexically_normal().generic_u8string();
    };
    const auto selected = normalize(selected_path);
    if (!SupportedFile(files, selected)) return {LaunchReason::UnsupportedEntry, {}};

    const auto prefix = Join(normalize(root), "");
    if (Trim(root).empty() || selected.compare(0, prefix.size(), prefix) != 0) {
        return {LaunchReason::EntryOutsideGame, {}};
    }
    const auto relative = RelativeEntry(files, selected.substr(prefix.size()));
    if (relative.empty()) return {LaunchReason::EntryOutsideGame, {}};
    if (!files.FileExists(Join(root, relative))) return {LaunchReason::EntryMissing, relative};
    return {LaunchReason::None, relative};
}

std::vector<std::string> RegisteredLaunchProviders() {
    std::vector<std::string> ids;
    const auto count = engine_get_runtime_provider_count();
    std::vector<char> buffer(64);
    for (uint32_t index = 0; index < count; ++index) {
        uint32_t size = 0;
        // Registry entries are append-only and the ABI does not limit IDs.
        while (engine_get_runtime_provider_id(index, buffer.data(), buffer.size(), &size) != ENGINE_RESULT_OK) {
            buffer.resize(buffer.size() * 2);
        }
        ids.emplace_back(buffer.data(), size);
    }
    return ids;
}

std::string ResolveSaveRuntime(std::string_view library_runtime, std::string_view actual_launch_path) {
    if (library_runtime != "kirikiri") return std::string(library_runtime);
    const std::string path(actual_launch_path);
    if (detection::DiskFiles().DirectoryExists(path) &&
        aetherkiri_auto_runtime_matches(path.c_str(), "artemis")) return "artemis";
    return "kirikiri";
}

AutomaticSaveSyncRoute ResolveAutomaticSaveSyncRoute(
    std::string_view game_root, std::string_view runtime, std::string_view launch_entry,
    std::string_view engine_option, ArtemisSaveDirectoryReader artemis_bank) {
    namespace fs = std::filesystem;
    if (game_root.find('\0') != game_root.npos || launch_entry.find('\0') != launch_entry.npos) return {};
    const auto candidate = fs::u8path(game_root);
    std::error_code error;
    if (!candidate.is_absolute() || !fs::is_directory(fs::symlink_status(candidate, error)) || error) return {};
    const auto root = fs::canonical(candidate, error);
    if (error || root.filename().empty()) return {};

    auto local = root / "savedata";
    std::string bank = "savedata";
    if (runtime == "qlie") {
        const auto entry_root = fs::canonical(fs::u8path(launch_entry), error);
        if (error || entry_root != root) return {};
        local = root / "SaveData";
    } else if (runtime == "reallive" || runtime == "siglus") {
        // The shared Apple sync protocol names these banks after the actual
        // game-local folder. AVG32 and UK2 still sync their parent savedata.
        const auto entry_root = fs::canonical(fs::u8path(launch_entry), error);
        if (error || entry_root != root) return {};
        local = runtime == "reallive" ? root / "savedata_rs" : SiglusSaveDirectory(root);
        bank = local.filename().u8string();
    } else if (runtime == "artemis" || (runtime == "kirikiri" && engine_option == "auto")) {
        const std::string path(launch_entry);
        const bool artemis = detection::DiskFiles().DirectoryExists(path) &&
            (engine_option == "artemis" ||
             (engine_option == "auto" && aetherkiri_auto_runtime_matches(path.c_str(), "artemis")));
        if (artemis) {
            // Only the scoped game's own save directory can be mirrored to a
            // cloud bank. A root-level or shared game asset path is unsuitable.
            const auto entry_root = fs::canonical(fs::u8path(path), error);
            if (error || entry_root != root || !artemis_bank) return {};
            local = artemis_bank(root);
            if (local.empty() || local.parent_path() != root) return {};
            // Only the original directory spelling uses the old cloud bank.
            if (local.filename() != "savedata") bank = "artemis-saves";
        } else if (runtime == "artemis") {
            return {};
        }
    }
    if (!SafeBankBelow(root, local)) return {};
    return {local.generic_u8string(), root.filename().generic_u8string(), std::move(bank)};
}

bool HasDirectoryArchiveExtension(const detection::Files &files, std::string_view path) {
    const auto name = FileName(path);
    const auto extension = files.Lower(Extension(name));
    return name.size() > extension.size() + 1 && (extension == "ain" || extension == "a");
}

LaunchRoute ResolveLaunch(const LaunchEnvironment &environment, const LaunchRequest &request) {
    LaunchRoute route;
    route.requested_host = request.host;
    route.native_requested = request.host == HostPreference::Native ||
                             (request.host == HostPreference::Automatic && request.prerelease);
    const auto &files = environment.files;
    const auto path = Slashes(request.path);
    if (Trim(path).empty()) {
        route.reason = LaunchReason::EmptyPath;
        return route;
    }
    route.root = Root(files, path);
    if (request.source == LaunchSource::Flash) {
        route.runtime = route.detected_runtime = "flash";
    } else if (request.source == LaunchSource::Library && path != route.root && files.Lower(Extension(path)) == "exe" &&
        !detection::UnityDirectory(files, route.root, path).empty()) {
        route.runtime = route.detected_runtime = "unity";
    } else {
        const auto metadata = Inspect(environment, route.root);
        route.detected_runtime = metadata.engine;
        // Keep the confirmed library identity if an unambiguous probe
        // requires a provider unavailable in this build.
        route.runtime = request.source == LaunchSource::Library &&
                        KeepPreviousRuntime(environment, metadata, request.previous_runtime)
            ? request.previous_runtime : route.detected_runtime;
    }
    if (request.source == LaunchSource::Flash ||
        (request.source == LaunchSource::Library && (route.runtime == "unity" || route.runtime == "renpy" || route.runtime == "tyranoscript" || route.runtime == "godot"))) {
        return DedicatedRoute(environment, std::move(route), request, path);
    }

    route.entry = path;
    const auto relative = RelativeEntry(files, request.selected_file);
    if (request.source == LaunchSource::Library && !DirectoryRuntime(route.runtime)) {
        const auto configured = Trim(request.selected_file);
        if (!configured.empty()) {
            if (!SupportedFile(files, configured)) {
                route.reason = LaunchReason::UnsupportedEntry;
                return route;
            }
            if (relative.empty()) {
                route.reason = LaunchReason::EntryOutsideGame;
                return route;
            }
            route.entry = Join(path, relative);
            if (!files.FileExists(route.entry)) {
                route.reason = LaunchReason::EntryMissing;
                route.error_entry = relative;
                return route;
            }
        } else if (route.runtime == "rfvp" && files.DirectoryExists(path)) {
            const auto hcb = detection::HcbEntry(files, path);
            if (!hcb.empty()) route.entry = Join(path, hcb);
        }
        const auto entry_root = Root(files, route.entry);
        // The existing direct-open path detects again for a hand-picked file
        // in a different directory. Keep that behavior for nested entries.
        if (entry_root != route.root) {
            route.root = entry_root;
            route.runtime = Inspect(environment, route.root).engine;
        }
    }
    if (DirectoryRuntime(route.runtime)) route.entry = route.root;

    route.player = "runtime";
    route.engine_option = route.runtime == "kirikiri" || route.runtime == "artemis" ||
                          route.runtime == "renpy" || route.runtime == "tyranoscript" ? "auto" : route.runtime;
    if (route.runtime == "artemis" && !Includes(environment.capabilities.providers, route.runtime)) {
        route.provider = ProviderStatus::Missing;
    } else if (route.engine_option == "auto") {
        route.provider = ProviderStatus::Deferred;
    } else {
        route.provider = Includes(environment.capabilities.providers, route.engine_option)
            ? ProviderStatus::Registered : ProviderStatus::Missing;
    }
    if (!environment.capabilities.common_player) {
        route.reason = LaunchReason::PlayerUnavailable;
    } else if (route.provider == ProviderStatus::Missing) {
        route.reason = LaunchReason::ProviderMissing;
    } else if ((route.runtime == "kirikiri" || route.runtime == "artemis") &&
               !HasKirikiriProject(files, route) && !HasAutomaticProvider(environment, route.entry)) {
        route.reason = LaunchReason::UnsupportedGame;
    } else if (route.native_requested && Includes(environment.capabilities.native_sessions, route.runtime)) {
        route.host = LaunchHost::Native;
    } else {
        route.host = LaunchHost::Legacy;
        if (route.native_requested) route.reason = LaunchReason::NativeUnavailable;
        else if (request.host == HostPreference::Legacy) route.reason = LaunchReason::LegacyRequested;
        else route.reason = LaunchReason::StableChannel;
    }
    route.startup_script = StartupScript(environment, request, route, relative);
    return route;
}

std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &input) {
    return InspectGameImport(environment, input, {});
}

std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &input, const std::string &previous_runtime) {
    return InspectGameImport(environment, input, previous_runtime, {});
}

std::optional<GameImportInfo> InspectGameImport(const LaunchEnvironment &environment,
                                               const std::string &input, const std::string &previous_runtime,
                                               const std::string &qlie_startup_script) {
    const auto &files = environment.files;
    const auto path = Slashes(input);
    if (Trim(path).empty()) return std::nullopt;
    const bool file_entry = files.FileExists(path);
    const bool directory_archive = file_entry && HasDirectoryArchiveExtension(files, path);
    if (file_entry ? !directory_archive && !SupportedFile(files, path) : !files.DirectoryExists(path)) {
        return std::nullopt;
    }

    GameImportInfo info;
    auto name_path = std::string_view(path);
    while (name_path.size() > 1 && name_path.back() == '/') name_path.remove_suffix(1);
    info.title = FileName(name_path);
    if (file_entry && files.Lower(Extension(path)) == "xp3") {
        info.title.resize(info.title.size() - 4);
    }

    const auto root = Root(files, path);
    info.metadata = Inspect(environment, environment.inspect ? root : path);
    if (directory_archive && !DirectoryRuntime(info.metadata.engine)) return std::nullopt;
    if (!file_entry && !DirectoryRuntime(info.metadata.engine)) {
        info.launch_file = RelativeEntry(files, info.metadata.launch_file);
    }

    auto routing = environment;
    routing.inspect = [&](const std::string &candidate) {
        return candidate == root ? info.metadata : Inspect(environment, candidate);
    };
    LaunchRequest request;
    request.source = file_entry && !directory_archive ? LaunchSource::Direct : LaunchSource::Library;
    request.path = directory_archive ? root : path;
    request.selected_file = info.launch_file;
    request.host = HostPreference::Native;
    request.previous_runtime = previous_runtime;
    request.qlie_startup_script = qlie_startup_script;
    info.route = ResolveLaunch(routing, request);
    if (!file_entry && KeepPreviousRuntime(environment, info.metadata, previous_runtime)) {
        info.metadata.engine = previous_runtime;
        info.metadata.launch_file.clear();
        info.metadata.signals.emplace_back("previous-library-runtime");
        info.launch_file.clear();
    }
    return info;
}

std::string LocalGameWritablePath(const LaunchRoute &route) {
    if (route.root.empty()) return {};
    if (route.runtime == "system3" || route.runtime == "xsystem35" || route.runtime == "xsystem4" ||
        route.runtime == "escude") {
        return Join(route.root, "savedata");
    }
    if (route.runtime == "minori" || route.runtime == "mages") {
        return Join(Join(route.root, "savedata"), route.runtime);
    }
    return {};
}

const char *HostPreferenceName(HostPreference host) {
    switch (host) {
        case HostPreference::Automatic: return "automatic";
        case HostPreference::Native: return "native";
        case HostPreference::Legacy: return "legacy";
    }
    return "automatic";
}

const char *LaunchHostName(LaunchHost host) {
    switch (host) {
        case LaunchHost::Native: return "native";
        case LaunchHost::Legacy: return "legacy";
        case LaunchHost::Dedicated: return "dedicated";
        case LaunchHost::None: return "unavailable";
    }
    return "unavailable";
}

const char *ProviderStatusName(ProviderStatus status) {
    switch (status) {
        case ProviderStatus::NotApplicable: return "not_applicable";
        case ProviderStatus::Deferred: return "deferred";
        case ProviderStatus::Registered: return "registered";
        case ProviderStatus::Missing: return "missing";
    }
    return "not_applicable";
}

const char *LaunchReasonName(LaunchReason reason) {
    switch (reason) {
        case LaunchReason::None: return "";
        case LaunchReason::StableChannel: return "stable_channel";
        case LaunchReason::LegacyRequested: return "legacy_requested";
        case LaunchReason::NativeUnavailable: return "native_session_unavailable";
        case LaunchReason::ProviderMissing: return "provider_missing";
        case LaunchReason::PlayerUnavailable: return "player_unavailable";
        case LaunchReason::EmptyPath: return "empty_path";
        case LaunchReason::UnsupportedEntry: return "unsupported_entry";
        case LaunchReason::EntryOutsideGame: return "entry_outside_game";
        case LaunchReason::EntryMissing: return "entry_missing";
        case LaunchReason::InvalidProject: return "invalid_project";
        case LaunchReason::UnsupportedGame: return "unsupported_game";
    }
    return "";
}

} // namespace aether::native_host
