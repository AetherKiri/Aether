#include "game_detection_adapter.h"
#ifdef __ANDROID__
#include <dlfcn.h>
#endif
#include "aether/native_host/nexas_save_bank.h"

#if defined(AETHERKIRI_WITH_ADVHD_SAVE_BANK)
#include "aether/native_host/advhd_save_storage.h"
#endif
#include "aether/native_host/bgi_save_bank.h"
#include "aether/native_host/catsystem2_save_bank.h"
#include "aether/native_host/cmvs_save_bank.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/n2system_save_bank.h"
#include "aether/native_host/ons_save_bank.h"
#include "aether/native_host/renpy_save_bank.h"
#if defined(AETHERINTERNAL_HAS_SYSTEMC)
#include "aether/native_host/systemc_save_bank.h"
#endif
#include "aether/native_host/yuris_save_bank.h"
#if defined(AETHERKIRI_WITH_N2SYSTEM)
#include "n2system_runtime.h"
#endif
#include <godot_cpp/classes/project_settings.hpp>
#include <godot_cpp/classes/class_db_singleton.hpp>
#include <godot_cpp/classes/dir_access.hpp>
#include <godot_cpp/classes/engine.hpp>
#include <godot_cpp/classes/file_access.hpp>
#include <godot_cpp/classes/os.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_string_array.hpp>

#if defined(AETHERKIRI_WITH_ARTEMIS_SAVE_BANK)
#include "aether/native_host/artemis_save_bank.h"
#endif

#if defined(AETHERKIRI_WITH_SOFTPAL) && __has_include("softpal_save_bank.h")
#include "softpal_save_bank.h"
#endif

namespace aether::godot_host {
namespace {

using namespace godot;
namespace detection = aether::game_detection;

String ToGodot(std::string_view value) {
    return String::utf8(value.data(), static_cast<int64_t>(value.size()));
}

std::string ToUtf8(const String &value) {
    const auto utf8 = value.utf8();
    return {utf8.get_data(), static_cast<size_t>(utf8.length())};
}

class GodotFile final : public detection::File {
public:
    explicit GodotFile(const Ref<FileAccess> &file) : file_(file) {}

    uint64_t Size() const override { return file_->get_length(); }

    std::string Read(uint64_t offset, size_t length) override {
        file_->seek(offset);
        const auto buffer = file_->get_buffer(static_cast<int64_t>(length));
        if (buffer.is_empty()) {
            return {};
        }
        return {reinterpret_cast<const char *>(buffer.ptr()), static_cast<size_t>(buffer.size())};
    }

private:
    Ref<FileAccess> file_;
};

class GodotFiles final : public detection::Files {
public:
    bool FileExists(const std::string &path) const override {
        return FileAccess::file_exists(ToGodot(path));
    }

    bool DirectoryExists(const std::string &path) const override {
        return DirAccess::dir_exists_absolute(ToGodot(path));
    }

    std::vector<detection::DirectoryEntry> List(const std::string &path, bool hidden) const override {
        std::vector<detection::DirectoryEntry> entries;
        auto directory = DirAccess::open(ToGodot(path));
        if (directory.is_null()) {
            return entries;
        }
        directory->set_include_hidden(hidden);
        if (directory->list_dir_begin() != OK) {
            return entries;
        }
        for (String name = directory->get_next(); !name.is_empty(); name = directory->get_next()) {
            const bool is_directory = directory->current_is_dir();
            entries.push_back({ToUtf8(name), is_directory, is_directory && directory->is_link(name)});
        }
        directory->list_dir_end();
        return entries;
    }

    std::unique_ptr<detection::File> Open(const std::string &path) const override {
        auto file = FileAccess::open(ToGodot(path), FileAccess::READ);
        if (file.is_null()) {
            return {};
        }
        return std::make_unique<GodotFile>(file);
    }

    std::string Lower(std::string_view value) const override {
        return ToUtf8(ToGodot(value).to_lower());
    }
};

} // namespace

godot::Dictionary InspectGame(const godot::String &path, const godot::String &probe_root) {
    const GodotFiles files;
    auto result = detection::Inspect(files, ToUtf8(path));
    if (!probe_root.is_empty()) {
        const auto disk_root = ProjectSettings::get_singleton()->globalize_path(probe_root);
        detection::ApplyProviderProbes(result, ToUtf8(disk_root));
    }
    PackedStringArray signals;
    for (const auto &signal : result.signals) {
        signals.append(ToGodot(signal));
    }
    Dictionary metadata;
    metadata["engine"] = ToGodot(result.engine);
    metadata["root"] = ToGodot(result.root);
    metadata["signals"] = signals;
    metadata["launchFile"] = ToGodot(result.launch_file);
    metadata["renpyDirectory"] = ToGodot(result.renpy_directory);
    if (!result.unity_directory.empty()) {
        metadata["unityDirectory"] = ToGodot(result.unity_directory);
    }
    if (result.provider_score > 0) {
        metadata["providerScore"] = result.provider_score;
    }
    return metadata;
}

godot::String InspectSpecialGame(const godot::String &path, const godot::String &runtime) {
    const GodotFiles files;
    const auto utf8 = ToUtf8(path);
    if (runtime == "tyranoscript") {
        return ToGodot(detection::TyranoEntry(files, utf8));
    }
    if (runtime == "renpy") {
        return ToGodot(detection::RenpyDirectory(files, utf8));
    }
    if (runtime == "flash") {
        return ToGodot(detection::InspectFlash(files, utf8).launch_file);
    }
    return {};
}

godot::Dictionary ResolveSoftPalLegacySaveBank(const godot::String &game, const godot::String &user_root) {
#if defined(AETHERKIRI_WITH_SOFTPAL) && __has_include("softpal_save_bank.h")
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) return {};
    const auto bank = aether::softpal::ResolveLegacySaveBank(std::filesystem::u8path(path),
                                                          std::filesystem::u8path(root));
    if (bank.files.empty()) return {};
    Array files;
    Dictionary names;
    for (const auto &[canonical, source] : bank.files) {
        const auto basename = ToGodot(source);
        files.append(basename);
        if (canonical != source) names[basename] = ToGodot(canonical);
    }
    Dictionary result;
    result["path"] = ToGodot(bank.path.generic_u8string());
    result["files"] = files;
    result["export_names"] = names;
    return result;
#else
    (void)game;
    (void)user_root;
    return {};
#endif
}

godot::Dictionary ResolveArtemisExportSaveBank(const godot::String &game, const godot::String &user_root) {
#if defined(AETHERKIRI_WITH_ARTEMIS_SAVE_BANK)
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) return {};
    const auto result = aether::native_host::ResolveArtemisScopedExport(std::filesystem::u8path(path),
                                                                      std::filesystem::u8path(root));
    Dictionary bank;
    if (result.unsafe) {
        bank["error"] = "unsafe_path";
    } else if (!result.bank.empty()) {
        bank["path"] = ToGodot(result.bank.generic_u8string());
        bank["local_path"] = ToGodot(result.local.generic_u8string());
    }
    return bank;
#else
    (void)game;
    (void)user_root;
    return {};
#endif
}

godot::Dictionary ResolveAdvhdExportSaveBank(const godot::String &game, const godot::String &user_root) {
#if defined(AETHERKIRI_WITH_ADVHD_SAVE_BANK)
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) return {};
    const auto game_root = std::filesystem::u8path(path);
    if (!aether::native_host::AdvhdAllowsLegacyExport(game_root)) return {};
    const auto bank = aether::native_host::FindAdvhdLegacyBank(game_root, {std::filesystem::u8path(root)});
    if (bank.files.empty()) return {};
    Array names;
    for (const auto &file : bank.files) names.append(ToGodot(file));
    Dictionary result;
    result["path"] = ToGodot(bank.root.generic_u8string());
    result["files"] = names;
    return result;
#else
    (void)game;
    (void)user_root;
    return {};
#endif
}

godot::Dictionary ResolveBgiExportSaveBank(const godot::String &game, const godot::String &user_root) {
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    Dictionary result;
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) {
        result["error"] = "save_location_unavailable";
        return result;
    }
    const auto bank = aether::native_host::ResolveBgiExportBank(std::filesystem::u8path(path),
                                                               std::filesystem::u8path(root));
    if (!bank.error.empty()) result["error"] = ToGodot(bank.error);
    else result["path"] = ToGodot(bank.root.generic_u8string());
    return result;
}

godot::Dictionary ResolveCatSystem2ExportSaveBank(const godot::String &game, const godot::String &user_root) {
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) return {};
    const auto bank = aether::native_host::ResolveCatSystem2ExportBank(std::filesystem::u8path(path),
                                                                    std::filesystem::u8path(root));
    Dictionary result;
    if (!bank.empty()) result["path"] = ToGodot(bank.generic_u8string());
    return result;
}

godot::Dictionary ResolveCmvsExportSaveBank(const godot::String &game, const godot::String &user_root) {
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    Dictionary result;
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) {
        result["error"] = "save_location_unavailable";
        return result;
    }
    const auto bank = aether::native_host::ResolveCmvsExportBank(std::filesystem::u8path(path),
                                                                std::filesystem::u8path(root));
    if (!bank.error.empty()) {
        result["error"] = ToGodot(bank.error);
        return result;
    }
    Array files;
    for (const auto &name : bank.files) files.append(ToGodot(name));
    result["path"] = ToGodot(bank.root.generic_u8string());
    result["files"] = files;
    return result;
}

Dictionary ResolveNexasSaveBank(const String &game, const String &user_root) {
    const auto selected = aether::native_host::InspectNexasSaveBank(
        std::filesystem::u8path(ToUtf8(game)), std::filesystem::u8path(ToUtf8(user_root)));
    Dictionary result;
    if (selected.error.empty()) result["path"] = ToGodot(selected.root.generic_u8string());
    else result["error"] = ToGodot(selected.error);
    return result;
}

godot::Dictionary ResolveN2SystemSaveBank(const godot::String &game, const godot::String &user_root) {
#if defined(AETHERKIRI_WITH_N2SYSTEM)
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) return {};
    const auto identity = aetherkiri::n2system::SaveIdentity(path);
    const auto bank = aether::native_host::ResolveN2SystemSaveBank(
        std::filesystem::u8path(path), std::filesystem::u8path(root), identity,
        aetherkiri::n2system::PendingMigrationFiles);
    Dictionary result;
    if (!bank.error.empty()) {
        result["error"] = ToGodot(bank.error);
    } else if (!bank.root.empty()) {
        result["path"] = ToGodot(bank.root.generic_u8string());
        result["archive_directory"] = ToGodot(bank.archive_directory);
        result["profile_directory"] = ToGodot(bank.profile_directory);
        if (!bank.migration_files.empty()) {
            Array files;
            for (const auto &name : bank.migration_files) files.append(ToGodot(name));
            Dictionary migration;
            migration["root"] = ToGodot(bank.migration_source.generic_u8string());
            migration["files"] = files;
            result["migration"] = migration;
        }
    }
    return result;
#else
    (void)game;
    (void)user_root;
    return {};
#endif
}

bool IsN2SystemSaveFile(const godot::String &relative) {
    return aether::native_host::IsN2SystemSaveFile(ToUtf8(relative));
}

godot::Dictionary ResolveOnsExportSaveBank(const godot::String &game, const godot::String &user_root) {
    const auto path = ToUtf8(game);
    const auto root = ToUtf8(user_root);
    Dictionary result;
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) {
        result["error"] = "save_location_unavailable";
        return result;
    }
    const auto bank = aether::native_host::ResolveOnsExportBank(std::filesystem::u8path(path),
                                                               std::filesystem::u8path(root));
    if (!bank.error.empty()) {
        result["error"] = ToGodot(bank.error);
        return result;
    }
    Dictionary sources;
    for (const auto &[name, file] : bank.files) {
        sources[ToGodot(name)] = ToGodot(file.parent_path().generic_u8string());
    }
    result["path"] = ToGodot(bank.root.generic_u8string());
    result["sources"] = sources;
    return result;
}

#if defined(AETHERINTERNAL_HAS_SYSTEMC)
godot::Dictionary ResolveSystemCExportSaveBank(const godot::String &game, const godot::String &user_root,
                                               const godot::String &encoding) {
    const auto identity = game.simplify_path().trim_suffix("/");
    const auto path = ToUtf8(identity);
    const auto root = ToUtf8(user_root);
    Dictionary result;
    if (path.find('\0') != path.npos || root.find('\0') != root.npos || root.empty()) {
        result["error"] = "save_location_unavailable";
        return result;
    }
    const auto user = std::filesystem::u8path(root).lexically_normal();
    const auto key = ToUtf8(identity.sha256_text().substr(0, 24));
    const auto bank = aether::native_host::ResolveSystemCExportBank(
        std::filesystem::u8path(path), user / "systemc_games" / key / "systemc", user, ToUtf8(encoding));
    if (!bank.error.empty()) {
        result["error"] = ToGodot(bank.error);
        return result;
    }
    Dictionary sources;
    for (const auto &[name, file] : bank.files) {
        sources[ToGodot(name)] = ToGodot(file.parent_path().generic_u8string());
    }
    result["path"] = ToGodot(bank.root.generic_u8string());
    result["sources"] = sources;
    return result;
}
#endif

godot::Dictionary ResolveRenpyExportSaveBank(const godot::String &game, const godot::String &user_root) {
    const auto game_path = game.simplify_path().trim_suffix("/");
    const auto user_path = user_root.simplify_path().trim_suffix("/");
    const auto path = ToUtf8(game_path);
    const auto user = ToUtf8(user_path);
    Dictionary result;
    if (path.find('\0') != path.npos || user.find('\0') != user.npos || user.empty()) {
        result["error"] = "save_location_unavailable";
        return result;
    }
    const auto prefix = user_path + String("/");
    const auto identity = game_path.begins_with(prefix) ? String("user://") + game_path.substr(prefix.length()) : game_path;
    const auto bank = aether::native_host::ResolveRenpyExportBank(std::filesystem::u8path(path),
                                                                 std::filesystem::u8path(user),
                                                                 ToUtf8(identity.sha256_text()));
    if (!bank.error.empty()) {
        result["error"] = ToGodot(bank.error);
        return result;
    }
    Array excluded;
    for (const auto &name : bank.exclude) excluded.append(ToGodot(name));
    result["path"] = ToGodot(bank.root.generic_u8string());
    result["exclude"] = excluded;
    return result;
}

godot::Dictionary ResolveYurisExportSaveBank(const godot::String &game, const godot::String &user_root) {
    const auto identity = game.strip_edges().simplify_path().trim_suffix("/");
    const auto path = ToUtf8(identity);
    const auto root = ToUtf8(user_root);
    Dictionary result;
    if (path.find('\0') != path.npos || root.find('\0') != root.npos) {
        result["error"] = "save_location_unavailable";
        return result;
    }
    const auto bank = aether::native_host::ResolveYurisExportBank(std::filesystem::u8path(path),
                                                                 std::filesystem::u8path(root),
                                                                 ToUtf8(identity.sha256_text()));
    if (!bank.error.empty()) {
        result["error"] = ToGodot(bank.error);
        return result;
    }
    Array excluded;
    excluded.append(aether::native_host::kYurisMigrationMarker);
    result["path"] = ToGodot(bank.root.generic_u8string());
    result["exclude"] = excluded;
    return result;
}

godot::String ResolveSaveRuntime(const godot::String &library_runtime, const godot::String &launch_entry) {
    return ToGodot(aether::native_host::ResolveSaveRuntime(ToUtf8(library_runtime), ToUtf8(launch_entry)));
}

godot::Dictionary ResolveAutomaticSaveSyncRoute(const godot::String &game_root, const godot::String &runtime,
                                                const godot::String &launch_entry, const godot::String &engine_option) {
    namespace routing = aether::native_host;
#if defined(AETHERKIRI_WITH_ARTEMIS_SAVE_BANK)
    const auto route = routing::ResolveAutomaticSaveSyncRoute(ToUtf8(game_root), ToUtf8(runtime),
        ToUtf8(launch_entry), ToUtf8(engine_option), &routing::ArtemisAutomaticSaveDirectory);
#else
    const auto route = routing::ResolveAutomaticSaveSyncRoute(ToUtf8(game_root), ToUtf8(runtime),
        ToUtf8(launch_entry), ToUtf8(engine_option));
#endif
    if (route.path.empty()) return {};
    Dictionary result;
    result["path"] = ToGodot(route.path);
    result["game"] = ToGodot(route.game);
    result["bank"] = ToGodot(route.bank);
    return result;
}

godot::Dictionary ResolveGameLaunch(const godot::Dictionary &request,
                                    const std::vector<std::string> &native_sessions,
                                    const godot::Callable &legacy_inspect,
                                    const godot::Callable &legacy_special_entry) {
    namespace routing = aether::native_host;
    const String source = request.get("source", "library");
    const String preference = request.get("host_preference", "automatic");
    routing::LaunchRequest launch;
    if (source == "direct") launch.source = routing::LaunchSource::Direct;
    else if (source == "probe") launch.source = routing::LaunchSource::Probe;
    else if (source == "flash") launch.source = routing::LaunchSource::Flash;
    if (preference == "native") launch.host = routing::HostPreference::Native;
    else if (preference == "legacy") launch.host = routing::HostPreference::Legacy;
    launch.path = ToUtf8(request.get("path", String()));
    launch.selected_file = ToUtf8(request.get("selected_file", String()));
    launch.startup_script = ToUtf8(request.get("startup_script", String()));
    launch.prerelease = request.get("prerelease", false);

    routing::LaunchCapabilities capabilities;
    capabilities.common_player = true;
    capabilities.providers = routing::RegisteredLaunchProviders();
    capabilities.native_sessions = native_sessions;
    if (ClassDBSingleton::get_singleton()->class_exists("AetherTyranoPlayer")) capabilities.dedicated_players.emplace_back("tyranoscript");
    if (ClassDBSingleton::get_singleton()->class_exists("AetherRenpyNativePlayer")) capabilities.dedicated_players.emplace_back("renpy");
    const auto os = OS::get_singleton();
    bool mobile_unity = false;
#ifdef __ANDROID__
    static const bool bundled_android_player = [] {
        void *library = dlopen("libemuimport.so", RTLD_LAZY | RTLD_LOCAL);
        if (!library) return false;
        bool present = dlsym(library, "EmuImportLegacyAndroid") != nullptr;
        dlclose(library);
        return present;
    }();
    mobile_unity = bundled_android_player;
#endif
    if (mobile_unity || ClassDBSingleton::get_singleton()->class_exists("AetherUnityPlayer") ||
        (os->get_name() == "Linux" && FileAccess::file_exists(
            os->get_executable_path().get_base_dir().path_join("aether-unity/aether-unity-host")))) {
        capabilities.dedicated_players.emplace_back("unity");
    }
    if (Engine::get_singleton()->has_singleton("AetherGuestProject")) capabilities.dedicated_players.emplace_back("godot");
    if (ClassDBSingleton::get_singleton()->class_exists("AetherFlashPlayer")) capabilities.dedicated_players.emplace_back("flash");

    const GodotFiles files;
    routing::LaunchEnvironment environment{files, capabilities, {}, {}, {}};
    environment.globalize = [](const std::string &path) {
        return ToUtf8(ProjectSettings::get_singleton()->globalize_path(ToGodot(path)));
    };
    if (legacy_inspect.is_valid()) {
        environment.inspect = [&](const std::string &root) {
            detection::Result result;
            result.root = root;
            result.engine = ToUtf8(String(legacy_inspect.call(ToGodot(root))));
            return result;
        };
    }
    if (legacy_special_entry.is_valid()) {
        environment.special_entry = [&](const std::string &path, const std::string &runtime) {
            return ToUtf8(String(legacy_special_entry.call(ToGodot(path), ToGodot(runtime))));
        };
    }

    const auto route = routing::ResolveLaunch(environment, launch);
    Dictionary result;
    result["detected_runtime"] = ToGodot(route.detected_runtime);
    result["runtime"] = ToGodot(route.runtime);
    result["engine_option"] = ToGodot(route.engine_option);
    result["player"] = ToGodot(route.player);
    result["root"] = ToGodot(route.root);
    result["entry"] = ToGodot(route.entry);
    result["startup_script"] = ToGodot(route.startup_script);
    result["provider_status"] = routing::ProviderStatusName(route.provider);
    result["requested_host"] = routing::HostPreferenceName(route.requested_host);
    result["native_requested"] = route.native_requested;
    result["host"] = routing::LaunchHostName(route.host);
    result["reason"] = routing::LaunchReasonName(route.reason);
    result["error_entry"] = ToGodot(route.error_entry);
    return result;
}

} // namespace aether::godot_host
