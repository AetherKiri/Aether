#include "aether/native_host/save_locations.h"

#include "AetherGameTextSettings.h"
#if defined(AETHER_NATIVE_HOST_GAME_TEXT)
#include "aether/native_host/game_text.h"
#endif
#include "alice_save_storage.h"
#include "../../xsystem4_runtime/src/ain_save_identity.h"
#include "aether/native_host/advhd_save_storage.h"
#include "aether/native_host/bgi_save_bank.h"
#include "aether/native_host/catsystem2_save_bank.h"
#include "aether/native_host/cmvs_save_bank.h"
#include "aether/native_host/ons_save_bank.h"
#include "aether/native_host/nexas_save_bank.h"
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
#include "aether/native_host/systemc_save_bank.h"
#endif
#include "aether/native_host/yuris_save_bank.h"
#include "aether/game_detection.h"
#include "apple_legacy_save_root.h"
#include "artemis_save_storage.h"
#include "bgi_save_storage.h"
#include "cmvs_save_storage.h"
#include "majiro_save_path.h"
#include "ons_save_migration.h"
#include "path_utils.h"
#include "renpy_save_storage.h"
#include "rfvp_save_migration.h"
#include "save_bank_files.h"
#include "save_hash.h"
#include "save_path_key.h"
#include "tyrano_save_storage.h"
#include "visualarts_save_storage.h"
#if defined(AETHER_NATIVE_HOST_WITH_N2SYSTEM) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
#include "aether/native_host/n2system_save_bank.h"
#include "n2system_runtime.h"
#endif

#if defined(__APPLE__) || defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
#include <unistd.h>
#endif

#if defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
#include <cerrno>
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
#include "aether/native_host/artemis_save_bank.h"
#endif

#include <nlohmann/json.hpp>

#include <algorithm>
#include <set>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;
namespace detection = aether::game_detection;
using detection::paths::Extension;
using detection::paths::Join;
using detection::paths::Trim;
using Json = nlohmann::json;

bool Directory(const fs::path &path) {
    std::error_code error;
    return !path.empty() && fs::is_directory(path, error);
}

fs::path Normalize(const fs::path &path) {
    auto normalized = path.lexically_normal();
    if (!normalized.has_filename() && normalized.has_relative_path()) normalized = normalized.parent_path();
    return normalized;
}

struct Paths {
    const fs::path game;
    const fs::path user;
    const fs::path saved;
    const detection::Files &files = detection::DiskFiles();

    fs::path Legacy(std::string_view relative) const {
        return user.empty() ? fs::path{} : user / fs::u8path(relative);
    }
};

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
bool IosContainerId(std::string_view id) {
    if (id.size() != 36) return false;
    for (size_t index = 0; index < id.size(); ++index) {
        const char digit = id[index];
        if (index == 8 || index == 13 || index == 18 || index == 23) {
            if (digit != '-') return false;
        } else if (!((digit >= '0' && digit <= '9') || (digit >= 'a' && digit <= 'f') ||
                     (digit >= 'A' && digit <= 'F'))) {
            return false;
        }
    }
    return true;
}

std::string PriorIosManagedPath(const fs::path &prior, std::string_view identity) {
    constexpr std::string_view sandbox = "/var/mobile/Containers/Data/Application/";
    const auto original = prior.generic_u8string();
    if (!prior.is_absolute() || Normalize(prior).generic_u8string() != original) return {};
    std::string_view stored = original;
    if (stored.compare(0, 9, "/private/") == 0) stored.remove_prefix(8);
    if (stored.compare(0, sandbox.size(), sandbox) != 0) return {};
    stored.remove_prefix(sandbox.size());
    constexpr size_t uuid_size = 36;
    if (!IosContainerId(stored.substr(0, uuid_size))) return {};
    stored.remove_prefix(uuid_size);
    constexpr std::string_view documents = "/Documents/Games/";
    constexpr std::string_view managed = "managed:";
    if (stored.compare(0, documents.size(), documents) != 0 ||
        stored.substr(documents.size()) != identity.substr(managed.size())) return {};
    return original;
}
#endif

aetherkiri::xsystem4::AinSaveIdentity AliceIdentity(const Paths &paths, std::string_view runtime) {
    const auto is_script = [&](const std::string &name) {
        if (runtime == "xsystem4") return Extension(name) == "ain";
        if (runtime == "system3") {
            return name == "adisk.dat" || name == "gdisk.dat" || name == "agame.dat" || name == "adisk.pat";
        }
        return name == "adisk.ald" || (name.size() >= 6 && name.compare(name.size() - 6, 6, "sa.ald") == 0);
    };
    const auto root = paths.game.generic_u8string();
    std::vector<std::pair<std::string, std::string>> scripts;
    for (const auto &entry : paths.files.List(root, false)) {
        auto lower = paths.files.Lower(entry.name);
        if (!entry.directory && !entry.symlink && is_script(lower)) {
            scripts.emplace_back(std::move(lower), entry.name);
        }
    }
    if (scripts.empty()) return {};
    std::stable_sort(scripts.begin(), scripts.end(), [](const auto &a, const auto &b) { return a.first < b.first; });
    const auto equal_ain = [&](const std::string &base, const std::string &alias) {
        auto left = paths.files.Open(Join(root, base));
        auto right = paths.files.Open(Join(root, alias));
        if (!left || !right || left->Size() != right->Size()) return false;
        return aetherkiri::xsystem4::EqualAinBytes(left->Size(),
            [&](uint64_t offset, size_t count) { return left->Read(offset, count); },
            [&](uint64_t offset, size_t count) { return right->Read(offset, count); });
    };
    const bool is_system4 = runtime == "xsystem4";
    uint64_t canonical = kFnvOffset;
    uint64_t previous = kFnvOffset;
    for (const auto &entry : scripts) {
        auto file = paths.files.Open(Join(root, entry.second));
        if (!file) return {};
        const auto count = std::min<uint64_t>(65536, file->Size());
        const auto data = file->Read(0, count);
        if (data.size() != count) return {};
        const auto size = std::to_string(file->Size());
        const auto hash = [&](uint64_t value) { return Fnv(data, Fnv(size, Fnv(entry.first, value))); };
        if (is_system4) previous = hash(previous);
        if (!is_system4 || !aetherkiri::xsystem4::IsIdenticalAinAlias(scripts, entry, equal_ain))
            canonical = hash(canonical);
    }
    return {Hex64(canonical, false), is_system4 && previous != canonical ? Hex64(previous, false) : std::string{}};
}

std::string MagesProfile(const Paths &paths) {
    constexpr std::string_view profiles[][4] = {
        {"chlcc", "script.cpk", "system.cpk", "script.cpk"},
        {"darling", "script.cls", "system.cpk", ""},
        {"rne", "script.cls", "system.cpk", "model.cpk"},
        {"cclcc", "script", "system.mpk", "bgeffect.mpk"},
        {"dash", "script.cls", "system.cls", "model.cls"},
        {"mo6tw", "script.cls", "system.cpk", ""},
        {"mo8", "script.mpk", "system.mpk", "bg1.mpk"},
    };
    const auto root = paths.game.generic_u8string();
    std::vector<std::string> children;
    for (const auto &entry : paths.files.List(root, false)) {
        if (entry.directory && !entry.symlink) children.push_back(entry.name);
    }
    std::sort(children.begin(), children.end());

    std::vector<std::string> folders{root};
    for (const auto &profile : profiles) {
        for (const auto &child : children) {
            if (paths.files.Lower(child) == profile[0]) folders.push_back(Join(root, child));
        }
    }
    for (const auto &child : children) {
        auto folder = Join(root, child);
        if (std::find(folders.begin(), folders.end(), folder) == folders.end()) folders.push_back(std::move(folder));
    }

    for (const auto &folder : folders) {
        std::vector<std::string> names;
        for (const auto &entry : paths.files.List(folder, false)) names.push_back(paths.files.Lower(entry.name));
        const auto contains = [&](std::string_view name) {
            return std::find(names.begin(), names.end(), name) != names.end();
        };
        const auto leaf = paths.files.Lower(detection::paths::FileName(folder));
        for (const auto &profile : profiles) {
            if (leaf == profile[0] && (contains(profile[1]) || contains(profile[2]))) return std::string(profile[0]);
        }
        for (const auto &profile : profiles) {
            if (!profile[3].empty() && contains(profile[1]) && contains(profile[2]) && contains(profile[3])) {
                return std::string(profile[0]);
            }
        }
    }
    return {};
}

std::string PortableProjectHash(const fs::path &game, const fs::path &user) {
    if (!user.empty() && game != user && Within(user, game)) {
        return SaveDigest("user://" + game.lexically_relative(user).generic_u8string());
    }
    return SaveDigest(game.generic_u8string());
}

fs::path RenpyBank(const Paths &paths) {
    return paths.Legacy("renpy_saves/" + PortableProjectHash(paths.game, paths.user));
}

bool ValidFont(std::string_view name) {
    if (name.empty()) return true;
    if (name.front() == '/' || name.find_first_of(":\\") != name.npos || name.find('\0') != name.npos) return false;
    for (const auto &part : fs::u8path(name)) {
        if (part == "..") return false;
    }
    const auto extension = detection::DiskFiles().Lower(Extension(name));
    return extension == "ttf" || extension == "otf";
}

std::string RfvpNls(std::string_view name, const detection::Files &files, bool legacy) {
    const auto value = files.Lower(Trim(name));
    if (value == "cp932" || value == "shift-jis" || value == "sjis") return "ShiftJIS";
    if (value == "cp936" || value == "gbk") return "GBK";
    if (value == "cp950" || value == "big5" || (legacy && value == "big-5")) return "Big5";
    if (value == "cp949" || (legacy && (value == "uhc" || value == "windows-949"))) return "Cp949";
    if (value == "utf-8" || value == "utf8") return "UTF8";
    return {};
}

std::string RfvpEncoding(const Paths &paths, const SaveLocationRequest &request) {
    std::string portable_legacy;
    [[maybe_unused]] bool has_portable_legacy = false;
    const auto config = Join(paths.game.generic_u8string(), "aether_config.json");
    if (paths.files.FileExists(config)) {
        const auto file = paths.files.Open(config);
        if (!file || file->Size() > 1024 * 1024) return {};
        const auto document = Json::parse(file->Read(0, file->Size()), nullptr, false);
        if (!document.is_object() || (document.contains("rendering") && !document["rendering"].is_object())) return {};
        if (document.contains("text")) {
            const auto &text = document["text"];
            if (!text.is_object() || (text.contains("font_file") &&
                (!text["font_file"].is_string() || !ValidFont(text["font_file"].get_ref<const std::string &>())))) {
                return {};
            }
            if (text.contains("encoding")) {
                if (!text["encoding"].is_string()) return {};
                const auto &encoding = text["encoding"].get_ref<const std::string &>();
                if (!encoding.empty()) {
                    if (encoding != "CP932" && encoding != "GBK" && encoding != "BIG5" &&
                        encoding != "CP949" && encoding != "UTF-8") return {};
                    return RfvpNls(encoding, paths.files, false);
                }
                const auto overridden = RfvpNls(request.rfvp_encoding_override, paths.files, false);
                return overridden.empty() ? "ShiftJIS" : overridden;
            }
            const auto portable = text.find("legacy_encoding");
            has_portable_legacy = portable != text.end();
            if (has_portable_legacy && portable->is_string()) {
                portable_legacy = aether::text::GameTextSettings::PortableLegacyEncoding(
                    "rfvp", portable->get_ref<const std::string &>());
            }
        }
    }
    const auto overridden = RfvpNls(request.rfvp_encoding_override, paths.files, false);
    if (!overridden.empty()) return overridden;
    if (!portable_legacy.empty()) return RfvpNls(portable_legacy, paths.files, false);
#if defined(AETHER_NATIVE_HOST_GAME_TEXT)
    if (!has_portable_legacy) {
        const auto imported = ReadGameTextFallback(paths.user, paths.game, "rfvp");
        if (!imported.empty()) return RfvpNls(imported, paths.files, false);
    }
#endif
    const auto legacy = RfvpNls(request.rfvp_encoding, paths.files, true);
    return legacy.empty() ? "ShiftJIS" : legacy;
}

struct RfvpBank {
    fs::path local;
    fs::path legacy;
    fs::path library_root;
    fs::path root;
    fs::path script;
    std::string encoding;
};

uint64_t RfvpSaveKey(const fs::path &root, const fs::path &script, std::string_view encoding) {
    constexpr std::string_view separator("\0", 1);
    return Fnv(encoding, Fnv(separator, Fnv(script.generic_u8string(), Fnv(separator, Fnv(root.generic_u8string())))));
}

RfvpBank RfvpLocation(const Paths &paths, const SaveLocationRequest &request) {
    std::string launch(Trim(request.startup_script));
    if (launch.empty()) launch = request.launch_file;
    if (paths.files.Lower(Extension(launch)) != "hcb") {
        if (!request.startup_script.empty()) return {};
        auto scan = paths.game;
        if (paths.files.Lower(Extension(launch)) == "exe") {
            const auto entry = (paths.game / fs::u8path(launch)).lexically_normal();
            if (!Within(paths.game, entry) || !paths.files.FileExists(entry.generic_u8string())) return {};
            scan = entry.parent_path();
            const auto files = paths.files.List(scan.generic_u8string(), true);
            const auto count = std::count_if(files.begin(), files.end(), [&](const auto &file) {
                return !file.directory && paths.files.Lower(Extension(file.name)) == "hcb";
            });
            if (count != 1) return {};
        }
        launch = detection::HcbEntry(paths.files, scan.generic_u8string());
        if (!launch.empty()) launch = (scan / fs::u8path(launch)).generic_u8string();
    }
    if (launch.empty()) return {};
    const auto chosen = (paths.game / fs::u8path(launch)).lexically_normal();
    if (!Within(paths.game, chosen)) return {};
    std::error_code error;
    const auto root = fs::canonical(paths.game, error);
    if (error) return {};
    const auto script = fs::canonical(chosen, error);
    if (error || !Within(root, script) || !fs::is_regular_file(script, error) || error ||
        paths.files.Lower(Extension(script.generic_u8string())) != "hcb") return {};

    const auto encoding = RfvpEncoding(paths, request);
    if (encoding.empty()) return {};
    auto save_root = root;
    // Direct file launches use the HCB's parent. An explicit startup script
    // passed with a directory keeps that directory as the runtime root.
    if (request.startup_script.empty()) {
        save_root = fs::canonical(chosen.parent_path(), error);
        if (error || !Within(root, save_root) || !Within(save_root, script)) return {};
    }
    const auto portable = RfvpSaveKey({}, script.lexically_relative(save_root), encoding);
    const auto legacy = RfvpSaveKey(save_root, script, encoding);
    return {save_root / "savedata" / "rfvp" / Hex64(portable), paths.Legacy("rfvp/" + Hex64(legacy)),
            root, save_root, script, encoding};
}

enum class LegacyBank { ReadOnly, ReadWrite, MoveForward };

fs::path Wa2LegacyFlagsBank(const Paths &paths, const fs::path &godot) {
    const auto preview = paths.Legacy("wa2");
    if (godot.empty() || !SafeBankBelow(paths.user, preview)) return preview;

    std::error_code error;
    const auto flags = fs::symlink_status(preview / "sysflags.bin", error);
    if (flags.type() != fs::file_type::not_found || (error && error != std::errc::no_such_file_or_directory)) {
        return preview;
    }
    const auto original = godot / "wa2";
    if (SafeBankBelow(godot, original) && fs::is_regular_file(fs::symlink_status(original / "sysflags.bin", error))) {
        return original;
    }
    return preview;
}

fs::path YurisLegacyBank(const Paths &paths, [[maybe_unused]] const SaveLocationRequest &request) {
    if (paths.user.empty()) return {};
    const auto identity = Normalize(fs::u8path(Trim(paths.game.generic_u8string())));
    const auto relative = "yuris/" + SaveDigest(identity.generic_u8string());
    const auto preview = paths.Legacy(relative);
    // Apple hosts can see the original bank when it is within the same app's
    // data directory. Older standalone builds also kept a bank of their own.
    const auto godot = AppleGodotUserRoot(paths.user);
    fs::path existing;
    const auto populated = [&](const fs::path &root, const fs::path &bank) {
        if (root.empty() || !SafeBankBelow(root, bank) || !Directory(bank)) return false;
        if (existing.empty()) existing = bank;
        return YurisBankHasSaveFiles(bank) != false;
    };
    if (populated(paths.user, preview)) return preview;
    if (const auto original = godot / relative; populated(godot, original)) return original;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    std::error_code error;
    const auto canonical = fs::weakly_canonical(paths.game, error);
    if (!error) {
        const auto managed = ManagedGameIdentity(canonical, request.managed_library);
        if (!managed.empty()) {
            const auto prior = PriorIosManagedPath(request.prior_game_root, managed);
            if (!prior.empty()) {
                const auto prior_relative = "yuris/" + SaveDigest(prior);
                const auto prior_preview = paths.Legacy(prior_relative);
                if (populated(paths.user, prior_preview)) return prior_preview;
                if (const auto prior_original = godot / prior_relative; populated(godot, prior_original)) {
                    return prior_original;
                }
            }
        }
    }
#endif
    return existing.empty() ? preview : existing;
}

// ReMajiro recognizes these regular files directly under a game's savedata.
std::vector<std::string> MajiroPortableFiles(const Paths &paths) {
    std::vector<std::string> files;
    if (!SafeBankBelow(paths.game, paths.saved)) return files;
    std::error_code error;
    for (fs::directory_iterator it(paths.saved, error), end; !error && it != end; it.increment(error)) {
        const auto status = it->symlink_status(error);
        if (error) break;
        if (!fs::is_regular_file(status)) continue;
        const auto extension = paths.files.Lower(it->path().extension().u8string());
        if (extension == ".mss" || extension == ".sav" || extension == ".fcd") {
            files.push_back(it->path().filename().u8string());
        }
    }
    if (error) return {};
    std::sort(files.begin(), files.end());
    return files;
}

bool PopulatedSaveBank(const fs::path &base, const fs::path &bank) {
    if (base.empty() || !SafeBankBelow(base, bank) || !Directory(bank)) return false;
    std::error_code error;
    const bool empty = fs::is_empty(bank, error);
    return !error && !empty;
}

#if defined(AETHER_NATIVE_HOST_WITH_ADVHD) && (defined(__APPLE__) || defined(__ANDROID__))
SaveBank FindAdvhdHostLegacyBank(const fs::path &game, const fs::path &user, bool first_only = false) {
#if defined(__ANDROID__)
    // An in-place Android upgrade can access the old Godot files directory.
    return FindAdvhdLegacyBank(game, {user}, first_only);
#elif defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    return FindAdvhdLegacyBank(game, {AppleGodotUserRoot(user)}, first_only);
#else
    return FindAdvhdLegacyBank(game, {user, AppleGodotUserRoot(user)}, first_only);
#endif
}
#endif

fs::path SystemCBankKey(std::string_view game) {
    return fs::path("systemc_games") / SaveDigest(game).substr(0, 24);
}

bool SystemCLegacyBankReady(const fs::path &base, const fs::path &bank) {
    if (!SafeBankBelow(base, bank)) return false;
    std::error_code error;
    if (!fs::is_regular_file(fs::symlink_status(bank / "global.json", error))) return false;
    for (fs::directory_iterator it(bank, error), end; !error && it != end; it.increment(error)) {
        if (it->path().extension() != ".json") continue;
        const auto status = it->symlink_status(error);
        if (error || fs::is_symlink(status)) return false;
    }
    return !error;
}

fs::path SystemCWritableRoot(const Paths &paths, const fs::path &godot,
                             [[maybe_unused]] const SaveLocationRequest &request) {
    if (paths.game.empty() || paths.user.empty()) return {};
    const auto key = SystemCBankKey(paths.game.generic_u8string());
    const auto preview = paths.user / key;
    if (godot.empty()) return preview;

    fs::path prior_key;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    if (!request.prior_game_root.empty()) {
        std::error_code error;
        const auto canonical = fs::weakly_canonical(paths.game, error);
        if (!error) {
            const auto managed = ManagedGameIdentity(canonical, request.managed_library);
            if (!managed.empty()) {
                const auto prior = PriorIosManagedPath(request.prior_game_root, managed);
                if (!prior.empty()) prior_key = SystemCBankKey(prior);
            }
        }
    }
#endif
    for (const auto &base : {paths.user, godot}) {
        for (const auto &candidate : {key, prior_key}) {
            if (candidate.empty()) continue;
            const auto root = base / candidate;
            if (SystemCLegacyBankReady(base, root / "systemc")) return root;
        }
    }
    return preview;
}

void AddBank(SaveLocations &result, const std::string &name, const fs::path &local,
             const fs::path &legacy = {}, LegacyBank mode = LegacyBank::ReadOnly,
             const std::vector<std::string> &files = {}) {
    const auto &existing = !Directory(local) && Directory(legacy) ? legacy : local;
    if (!existing.empty()) result.for_export.emplace(name, SaveBank{existing, files});
    const auto &target = mode == LegacyBank::ReadWrite ? existing : local;
    if (!target.empty()) result.for_restore.emplace(name, SaveBank{target, files});
    if (mode == LegacyBank::MoveForward && !legacy.empty()) result.migration_sources.emplace(name, legacy);
}

void AddQlieBank(SaveLocations &result, const Paths &paths, const fs::path &godot,
                 const fs::path &managed_library, fs::path &godot_migration_bank) {
    const auto local = paths.game / "SaveData";
    AddBank(result, "main", local);
    if (HasSaveBankMarker(local / kMarker)) return;

    fs::path legacy;
    bool fallback_was_active = false;
    for (const auto &base : {paths.user, godot}) {
        if (base.empty()) continue;
        auto identity = paths.game.generic_u8string();
        if (paths.game != base && Within(base, paths.game)) {
            identity = "user://" + paths.game.lexically_relative(base).generic_u8string();
        } else if (base == godot && !managed_library.empty() &&
                   paths.game.parent_path() == Normalize(managed_library)) {
            // A game imported into the Flutter library may once have had
            // the same name under the shared Godot user://Games directory.
            identity = "user://Games/" + paths.game.filename().generic_u8string();
        }
        const auto candidate = base / "qlie_saves" / SaveDigest(identity) / "SaveData";
        if (!SafeBankBelow(base, candidate.parent_path())) continue;
        if (HasSaveBankMarker(candidate.parent_path() / kQlieLegacyBankMarker)) {
            legacy = candidate;
            fallback_was_active = true;
            break;
        }
        if (legacy.empty() && SafeBankBelow(base, candidate) && Directory(candidate)) legacy = candidate;
    }
    if (legacy.empty()) return;
    if (fallback_was_active || !Directory(local)) result.for_export.at("main").root = legacy;
    if (fallback_was_active && !Directory(legacy)) {
        result.restore_error = "save_location_unavailable";
        return;
    }
    result.migration_sources.emplace("main", legacy);
    if (!godot.empty() && Within(godot, legacy)) godot_migration_bank = legacy;
}

#if defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
std::error_code CmvsPathAccess(const fs::path &path, int mode) {
    return access(path.c_str(), mode) == 0 ? std::error_code{} : std::error_code(errno, std::generic_category());
}

std::error_code CmvsLocalBankAccess(const fs::path &game, const fs::path &local) {
    std::error_code error;
    const auto status = fs::symlink_status(local, error);
    if (error == std::errc::no_such_file_or_directory) return CmvsPathAccess(game, W_OK | X_OK);
    if (error) return error;
    if (!fs::is_directory(status)) return std::make_error_code(std::errc::operation_not_permitted);

    // The provider checks the existing lock before testing directory writes.
    const auto lock = local / ".cmvs-system.lock";
    const auto lock_status = fs::symlink_status(lock, error);
    if (error == std::errc::no_such_file_or_directory) return CmvsPathAccess(local, W_OK | X_OK);
    if (error) return error;
    if (!fs::is_regular_file(lock_status)) return std::make_error_code(std::errc::operation_not_permitted);
    const auto lock_size = fs::file_size(lock, error);
    if (error) return error;
    if (lock_size != 0) return std::make_error_code(std::errc::invalid_argument);
    if (const auto access_error = CmvsPathAccess(lock, R_OK | W_OK); access_error) return access_error;
    return CmvsPathAccess(local, W_OK | X_OK);
}

SaveLocations ResolveCmvsArchiveLocations(const Paths &paths) {
    std::error_code error;
    const auto game = fs::canonical(paths.game, error);
    if (error) return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    const auto local = game / "savedata";
    const auto capability = CmvsLocalBankAccess(game, local);
    if (!capability) {
        SaveLocations result;
        AddBank(result, "main", local);
        return result;
    }
    if (capability != std::errc::permission_denied && capability != std::errc::read_only_file_system) {
        const auto failure = capability == std::errc::operation_not_permitted ? "unsafe_path" : "save_location_unavailable";
        return {{}, {}, failure, failure};
    }
    if (paths.user.empty()) return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    const auto user = fs::weakly_canonical(paths.user, error);
    if (error) return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    const auto bank = CmvsSaveBankPath(user, game.generic_u8string());
    if (Within(game, bank) || !SafeBankBelow(user, bank)) return {{}, {}, "unsafe_path", "unsafe_path"};
    SaveLocations result;
    AddBank(result, "main", bank);
    return result;
}
#endif

#if defined(__APPLE__)
void AddAppleMajiroBank(SaveLocations &result, const Paths &paths, const fs::path &godot,
                        const fs::path &writable, [[maybe_unused]] const SaveLocationRequest &request,
                        fs::path &godot_migration_bank) {
    const auto local = writable / "savedata";
    AddBank(result, "main", local);
    if (!SafeBankBelow(paths.user, local) || PopulatedSaveBank(paths.user, local)) return;

    const auto absolute = MajiroSaveRoot(paths.game, paths.user);
    if (absolute.empty()) return;
    std::vector<fs::path> keys{(absolute / "savedata").lexically_relative(paths.user)};
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    std::error_code error;
    const auto canonical = fs::weakly_canonical(paths.game, error);
    if (!error) {
        const auto identity = ManagedGameIdentity(canonical, request.managed_library);
        if (!identity.empty()) {
            const auto prior = PriorIosManagedPath(request.prior_game_root, identity);
            if (!prior.empty() && prior != paths.game.generic_u8string()) {
                // The old path only provides a hash for the current app's data roots.
                const auto previous = MajiroSaveRoot(fs::u8path(prior), paths.user);
                if (!previous.empty()) keys.push_back((previous / "savedata").lexically_relative(paths.user));
            }
        }
    }
#endif
    const auto select = [&](const fs::path &source) {
        result.for_export.at("main").root = source;
        result.migration_sources.emplace("main", source);
    };
    for (const auto &key : keys) {
        const auto preview = paths.user / key;
        if (preview != local && PopulatedSaveBank(paths.user, preview)) {
            select(preview);
            return;
        }
    }
    for (const auto &key : keys) {
        const auto original = godot / key;
        if (LegacyBankHasSaveFiles(godot, {original, {}})) {
            godot_migration_bank = original;
            select(original);
            return;
        }
    }

    auto portable = MajiroPortableFiles(paths);
    if (!portable.empty()) {
        select(paths.saved);
        result.for_export.at("main").files = std::move(portable);
    }
}

SaveLocations AppleBgiSaveLocations(const Paths &paths, const fs::path &godot,
                                   [[maybe_unused]] const SaveLocationRequest &request) {
    std::error_code error;
    if (fs::is_symlink(fs::symlink_status(paths.saved, error))) return {{}, {}, "unsafe_path", "unsafe_path"};

    std::vector<fs::path> keys;
    AppendBgiSaveBankKeys(keys, paths.game.generic_u8string());
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto canonical = fs::weakly_canonical(paths.game, error);
    if (!error) {
        const auto identity = ManagedGameIdentity(canonical, request.managed_library);
        if (!identity.empty()) {
            auto prior = PriorIosManagedPath(request.prior_game_root, identity);
            if (!prior.empty()) {
                AppendBgiSaveBankKeys(keys, prior);
                // BGI hashes the lexical spelling used to open the old game.
                if (prior.compare(0, 5, "/var/") == 0) prior.insert(0, "/private");
                else prior.erase(0, 8);
                AppendBgiSaveBankKeys(keys, prior);
            }
        }
    }
#endif
    const auto target = Directory(paths.saved) || CanWriteSaveBank(paths.game, paths.saved)
        ? paths.saved : paths.user / keys.front();
    if (target != paths.saved && !SafeBankBelow(paths.user, target)) return {{}, {}, "unsafe_path", "unsafe_path"};

    SaveLocations result;
    AddBank(result, "main", target);
    if (PopulatedSaveBank(target == paths.saved ? paths.game : paths.user, target)) return result;
    for (const auto &key : keys) {
        const auto candidate = paths.user / key;
        // An existing standalone bank may contain only a migration marker.
        if (!PopulatedSaveBank(paths.user, candidate)) continue;
        result.for_export.at("main").root = candidate;
        result.migration_sources.emplace("main", candidate);
        return result;
    }
    if (const auto source = FindBgiLegacySaveBank(godot, keys); !source.empty()) {
        result.for_export.at("main").root = source;
        result.migration_sources.emplace("main", source);
    }
    return result;
}

void AddAppleRenpyBank(SaveLocations &result, const Paths &paths, const fs::path &godot,
                       fs::path &godot_migration_bank) {
    if (SafeBankBelow(paths.game, paths.saved) && Directory(paths.saved) && HasRenpySave(paths.saved)) {
        AddBank(result, "main", paths.saved);
        return;
    }

    const auto preview = RenpyBank(paths);
    const bool preview_safe = !preview.empty() && SafeBankBelow(paths.user, preview);
    const bool preview_exists = preview_safe && Directory(preview);
    if (preview_exists && HasRenpySave(preview)) {
        AddBank(result, "main", preview);
        return;
    }

    if (!godot.empty()) {
        const auto original = godot / "renpy_saves" / PortableProjectHash(paths.game, godot);
        if (SafeBankBelow(godot, original) && Directory(original) && HasRenpySave(original, false)) {
            godot_migration_bank = original;
        }
    }
    const bool was_using_empty_preview = godot_migration_bank.empty() && preview_exists && !Directory(paths.saved);
    const auto &target = preview_safe && (was_using_empty_preview || !CanWriteSaveBank(paths.game, paths.saved))
        ? preview : paths.saved;
    AddBank(result, "main", target, godot_migration_bank, LegacyBank::MoveForward);
    if (!godot_migration_bank.empty()) result.for_export.at("main").root = godot_migration_bank;
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
#if defined(__APPLE__)
fs::path FindAppleArtemisSource(const Paths &paths, const ArtemisSaveLayout &layout,
                               const SaveLocationRequest &request, const fs::path &godot,
                               bool include_current_preview) {
    if (!layout.keyed || godot.empty()) return {};
    const auto relative = layout.relative.empty() ? fs::path("savedata") : layout.relative;
    std::vector<fs::path> keys{ArtemisApplicationBank(layout.game.generic_u8string(), relative)};
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto identity = ManagedGameIdentity(layout.game, request.managed_library);
    if (!identity.empty()) {
        auto prior = PriorIosManagedPath(request.prior_game_root, identity);
        if (!prior.empty()) {
            if (prior.compare(0, 5, "/var/") == 0) prior.insert(0, "/private");
            keys.push_back(ArtemisApplicationBank(prior, relative));
            keys.push_back(ArtemisApplicationBank(std::string_view(prior).substr(8), relative));
        }
    }
#else
    (void)request;
#endif
    for (const auto &base : {paths.user, godot}) {
        const auto first = base == paths.user && !include_current_preview ? 1u : 0u;
        for (size_t i = first; i < keys.size(); ++i) {
            const auto bank = base / keys[i];
            if (LegacyBankHasSaveFiles(base, {bank, {}})) return bank;
        }
    }
    return {};
}
#endif

void AddArtemisBank(SaveLocations &result, const Paths &paths,
                    [[maybe_unused]] const SaveLocationRequest &request,
                    [[maybe_unused]] const fs::path &godot,
                    [[maybe_unused]] fs::path &godot_migration_bank) {
    const auto layout = ReadArtemisSaveLayout(paths.game);
    if (layout.unsafe) {
        result.export_error = result.restore_error = "unsafe_path";
        return;
    }
    if (layout.relative.empty() || layout.relative == ".") {
        // Root-level Artemis saves and game assets can share names and file types.
        // Keep the existing savedata exchange for older installations in this case.
        AddBank(result, "main", paths.saved);
        return;
    }

    const auto local = paths.game / layout.relative;
    if (!SafeBankBelow(paths.game, local)) {
        result.export_error = result.restore_error = "unsafe_path";
        return;
    }
    if (paths.user.empty()) {
        AddBank(result, "main", local);
        return;
    }

#if defined(__APPLE__)
    if (layout.keyed && !godot.empty()) {
        const auto legacy = FindAppleArtemisSource(paths, layout, request, godot, true);
        if (!legacy.empty() && SafeBankBelow(godot, legacy)) godot_migration_bank = legacy;
        AddBank(result, "main", local, legacy, LegacyBank::MoveForward);
        if (!legacy.empty() && !LegacyBankHasSaveFiles(paths.game, {local, {}})) {
            result.for_export.at("main").root = legacy;
        }
        return;
    }
#endif
    const auto legacy = paths.user / (layout.keyed
        ? ArtemisApplicationBank(layout.game.generic_u8string(), layout.relative) : layout.relative);
    if (legacy != local && SafeBankBelow(paths.user, legacy) && Directory(legacy)) {
        AddBank(result, "main", local, legacy, LegacyBank::MoveForward);
        if (layout.keyed) result.for_export.at("main").root = ArtemisExportBank(paths.game, local, paths.user, legacy);
    } else {
        AddBank(result, "main", local);
    }
}
#endif

} // namespace

fs::path AppleGodotUserRoot([[maybe_unused]] const fs::path &user_root) {
#if defined(__APPLE__)
    const auto user = Normalize(user_root);
    const auto support = user.parent_path();
    if (!user.is_absolute() || user.filename() != "Aether ONS Preview" ||
        support.filename() != "Application Support") return {};
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto library = support.parent_path();
    if (library.filename() != "Library") return {};
    const auto documents = library.parent_path() / "Documents";
    return SafeBankBelow(library.parent_path(), documents) ? documents : fs::path{};
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    return SafeBankBelow(support, godot) ? godot : fs::path{};
#endif
#else
    return {};
#endif
}

fs::path CatSystem2WritableRoot(const fs::path &game_root, const fs::path &user_root) {
    const auto game = Normalize(game_root);
    const auto user = Normalize(user_root);
    if (!game.is_absolute() || !user.is_absolute()) return {};
    const auto local = game / "savedata";
    std::error_code error;
    const auto status = fs::symlink_status(local, error);
    if ((error && error != std::errc::no_such_file_or_directory) || fs::is_symlink(status)) return {};
    const auto storage = ResolveCatSystem2SaveStorage(game, user, AppleGodotUserRoot(user));
    if (!fs::is_directory(status) && !SafeBankBelow(storage.writable_root, storage.fallback)) return {};
    return storage.writable_root;
}

#if defined(AETHER_NATIVE_HOST_WITH_ADVHD) && (defined(__APPLE__) || defined(__ANDROID__))
std::optional<fs::path> AdvhdLegacySaveRoot(const fs::path &game_root, const fs::path &user_root) {
    std::error_code error;
    const auto game = fs::canonical(game_root, error);
    if (error || !SafeBankBelow(game, game / "savedata")) return std::nullopt;

    // A nonempty input makes the provider commit its one-time migration.
    const auto legacy = FindAdvhdHostLegacyBank(game, Normalize(user_root), true);
    return legacy.root.parent_path();
}
#endif

fs::path YurisLegacySaveRoot(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    if (!game.is_absolute() || !user.is_absolute()) return {};
    const auto bank = YurisLegacyBank({game, user, game / "savedata"}, request);
    const auto godot = AppleGodotUserRoot(user);
    return (SafeBankBelow(user, bank) || (!godot.empty() && SafeBankBelow(godot, bank))) ? bank : fs::path{};
}

fs::path SystemCLegacyWritableRoot(const fs::path &game_root, const fs::path &user_root) {
    return SystemCLegacyWritableRoot({game_root, user_root, "systemc"});
}

fs::path SystemCLegacyWritableRoot(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    return SystemCWritableRoot({game, user, game / "savedata"}, AppleGodotUserRoot(user), request);
}

#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
SystemCExportBank ResolveNativeSystemCExport(const SaveLocationRequest &request, const std::string &encoding) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    if (!user.empty() && !user.is_absolute()) return {{}, {}, "save_location_unavailable"};
    const auto godot = AppleGodotUserRoot(user);
    const auto writable = SystemCWritableRoot({game, user, game / "savedata"}, godot, request);
    const auto legacy = writable.empty() ? fs::path{} : writable / "systemc";
    return ResolveSystemCExportBank(game, legacy, !godot.empty() && Within(godot, legacy) ? godot : user, encoding);
}
#endif

#if defined(__linux__) && !defined(__ANDROID__)
fs::path RenpyLegacySaveRoot(const fs::path &game_root, const fs::path &user_root) {
    const auto game = Normalize(game_root);
    const auto user = Normalize(user_root);
    if (!game.is_absolute() || !user.is_absolute()) return {};
    const Paths paths{game, user, game / "savedata"};
    const auto bank = RenpyBank(paths);
    return SafeBankBelow(user, bank) ? bank : fs::path{};
}
#endif

#if defined(__APPLE__)
fs::path AppleBgiLegacyUserData(const fs::path &user_root) {
    const auto godot = AppleGodotUserRoot(user_root);
    if (godot.empty()) return {};
    const auto data = godot / "UserData";
    return SafeBankBelow(godot, data) && Directory(data) ? data : fs::path{};
}

fs::path AppleCmvsLegacySaveRoot(const SaveLocationRequest &request) {
    const auto original = AppleGodotUserRoot(request.user_root);
    if (original.empty() || !request.game_root.is_absolute()) return {};
    std::error_code error;
    const auto game = fs::canonical(request.game_root, error);
    if (error || !Directory(game)) return {};

    const auto find = [&](std::string_view identity) -> fs::path {
        const auto bank = CmvsSaveBankPath(original, identity);
        if (LegacyBankHasSaveFiles(original, {bank, {}, {".cmvs-system.lock"}})) return bank;
        return {};
    };
    if (auto current = find(game.generic_u8string()); !current.empty()) return current;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto managed = ManagedGameIdentity(game, request.managed_library);
    if (!managed.empty()) {
        auto prior = PriorIosManagedPath(request.prior_game_root, managed);
        if (!prior.empty()) {
            // The provider hashes the canonical spelling on device.
            if (prior.compare(0, 5, "/var/") == 0) prior.insert(0, "/private");
            if (auto canonical = find(prior); !canonical.empty()) return canonical;
            return find(std::string_view(prior).substr(8));
        }
    }
#endif
    return {};
}

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
fs::path AppleArtemisLegacySaveRoot(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    const auto original = AppleGodotUserRoot(user);
    if (original.empty() || !game.is_absolute() || !Directory(game)) return {};
    const auto has_keys = [](const fs::path &root) {
        const auto directory = root / ".artemis-games";
        return SafeBankBelow(root, directory) && Directory(directory);
    };
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const bool has_prior_preview = !request.prior_game_root.empty() && has_keys(user);
#else
    constexpr bool has_prior_preview = false;
#endif
    if (!has_keys(original) && !has_prior_preview) return {};
    const Paths paths{game, user, game / "savedata"};
    const auto layout = ReadArtemisSaveLayout(paths.game);
    if (!layout.relative.empty() && !SafeBankBelow(game, game / layout.relative)) return {};
    const auto source = FindAppleArtemisSource(paths, layout, request, original, false);
    if (source.empty()) return {};
    std::error_code error;
    const auto canonical = fs::canonical(source, error);
    return error ? fs::path{} : canonical;
}
#endif

std::optional<AppleRfvpStorage> ResolveAppleRfvpStorage(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    const auto godot = AppleGodotUserRoot(user);
    if (godot.empty()) return std::nullopt;
    if (!game.is_absolute() || !Directory(game) || !user.is_absolute()) return AppleRfvpStorage{};
    const auto bank = RfvpLocation({game, user, game / "savedata"}, request);
    if (bank.local.empty() || !SafeBankBelow(bank.root, bank.local / "save")) return AppleRfvpStorage{};

    AppleRfvpStorage result{bank.local, bank.legacy, {}, {}, SafeBankBelow(user, bank.legacy / "save")};
    if (PopulatedSaveBank(bank.root, bank.local)) return result;
    std::vector<fs::path> keys{fs::path("rfvp") / bank.legacy.filename()};
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto identity = ManagedGameIdentity(bank.library_root, request.managed_library);
    if (!identity.empty()) {
        auto prior = PriorIosManagedPath(request.prior_game_root, identity);
        if (!prior.empty()) {
            // Rust canonicalizes /var to /private/var on a real iOS device.
            if (prior.compare(0, 5, "/var/") == 0) prior.insert(0, "/private");
            auto old_root = fs::u8path(prior);
            if (bank.root != bank.library_root) old_root /= bank.root.lexically_relative(bank.library_root);
            const auto old_script = old_root / bank.script.lexically_relative(bank.root);
            keys.emplace_back(fs::path("rfvp") / Hex64(RfvpSaveKey(old_root, old_script, bank.encoding)));
        }
    }
#endif
    for (const auto &base : {user, godot}) {
        for (const auto &key : keys) {
            const auto slots = base / key / "save";
            if (!SafeBankBelow(base, slots)) continue;
            std::vector<std::string> files;
            std::error_code error;
            for (fs::directory_iterator it(slots, error), end; !error && it != end; it.increment(error)) {
                const auto name = it->path().filename().u8string();
                if (IsSaveMetadata(name) || name.compare(0, kStagePrefix.size(), kStagePrefix) == 0) continue;
                if (fs::is_regular_file(it->symlink_status(error))) files.push_back("save/" + name);
            }
            if (!error && !files.empty()) {
                result.source = slots.parent_path();
                std::sort(files.begin(), files.end());
                result.files = std::move(files);
                return result;
            }
        }
    }
    return result;
}

std::optional<AppleOnsStorage> ResolveAppleOnsStorage(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    const auto godot = AppleGodotUserRoot(user);
    if (godot.empty()) return std::nullopt;
    if (!game.is_absolute() || !Directory(game) || !user.is_absolute()) return AppleOnsStorage{};

    const Paths paths{game, user, game / "savedata"};
    const auto prefix = OnsSaveDirectoryPrefix(game);
    const auto key = Fnv(game.generic_u8string(), kLegacyFnvOffset);
    const auto fallback = user / (prefix + Hex64(key));
    std::error_code error;
    if (fs::is_symlink(fs::symlink_status(paths.saved, error)) || !SafeBankBelow(user, fallback)) {
        return AppleOnsStorage{};
    }

    AppleOnsStorage result{CanWriteSaveBank(game, paths.saved) ? paths.saved : fallback, {}};
    std::vector<uint64_t> keys{key};
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto canonical = fs::weakly_canonical(game, error);
    if (!error) {
        const auto identity = ManagedGameIdentity(canonical, request.managed_library);
        if (!identity.empty()) {
            const auto prior = PriorIosManagedPath(request.prior_game_root, identity);
            if (!prior.empty()) keys.push_back(Fnv(prior, kLegacyFnvOffset));
        }
    }
#endif
    for (const auto &base : {user, godot}) {
        for (const auto &identity : keys) {
            for (const auto &suffix : {Hex64(identity), GodotHex(identity, 16)}) {
                const auto bank = base / (prefix + suffix);
                if (bank == result.target || !SafeBankBelow(base, bank) ||
                    std::find(result.sources.begin(), result.sources.end(), bank) != result.sources.end()) continue;
                result.sources.push_back(bank);
            }
        }
    }
    result.sources.push_back(game);
    return result;
}
#endif

std::string RfvpEncodingOption(std::string_view value) {
    const auto nls = RfvpNls(value, detection::DiskFiles(), false);
    if (nls == "ShiftJIS") return "sjis";
    if (nls == "GBK") return "gbk";
    if (nls == "Big5") return "big5";
    if (nls == "Cp949") return "cp949";
    if (nls == "UTF8") return "utf8";
    return {};
}

SaveLocations ResolveSaveLocations(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    if (!game.is_absolute() || !Directory(game) || (!user.empty() && !user.is_absolute()) || request.runtime.empty()) {
        return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    }
    const Paths paths{game, user, game / "savedata"};
    const auto &runtime = request.runtime;
    const bool alice = IsAliceSaveRuntime(runtime);
    const auto godot = runtime == "wa2" || runtime == "mages" || runtime == "yuris" || runtime == "artemis" ||
        runtime == "catsystem2" || runtime == "systemc" || runtime == "kaguya" || runtime == "nexas" ||
        runtime == "tyranoscript" || runtime == "renpy" || runtime == "majiro" || runtime == "advhd" ||
        runtime == "qlie" || alice
        ? AppleGodotUserRoot(user) : fs::path{};
    auto game_bank_root = game;
    fs::path godot_migration_bank;
    SaveLocations result;
    if (runtime == "flash") {
        return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    }
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
    if (runtime == "cmvs") return ResolveCmvsArchiveLocations(paths);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_N2SYSTEM) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
    if (runtime == "n2system") {
        const auto identity = aetherkiri::n2system::SaveIdentity(game.u8string());
        const auto bank = ResolveN2SystemSaveBank(game, user, identity, aetherkiri::n2system::PendingMigrationFiles);
        if (!bank.error.empty()) return {{}, {}, bank.error, bank.error};
        if (!bank.root.empty()) {
            AddBank(result, "main", bank.root);
            result.for_export.at("main").archive_directory = bank.archive_directory;
            result.for_restore.at("main").archive_directory = bank.archive_directory;
            result.n2system_profile = bank.profile_directory;
            for (const auto &file : bank.migration_files) {
                result.export_overlay.emplace("main/" + bank.profile_directory + "/" + file,
                                              bank.migration_source / fs::u8path(file));
            }
            return result;
        }
    }
#endif
    if (runtime == "qlie") {
        AddQlieBank(result, paths, godot, request.managed_library, godot_migration_bank);
    } else if (runtime == "systemnnn") {
        std::string folder = "sav";
        if (!Directory(game / folder)) {
            std::vector<std::string> matches;
            for (const auto &entry : paths.files.List(game.generic_u8string(), false)) {
                if (entry.directory && paths.files.Lower(entry.name) == "sav") matches.push_back(entry.name);
            }
            if (!matches.empty()) folder = *std::min_element(matches.begin(), matches.end());
        }
        AddBank(result, "main", game / folder);
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
    } else if (runtime == "artemis") {
        AddArtemisBank(result, paths, request, godot, godot_migration_bank);
#endif
    } else if (runtime == "renpy") {
#if defined(__APPLE__)
        AddAppleRenpyBank(result, paths, godot, godot_migration_bank);
#elif defined(__ANDROID__) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
        AddBank(result, "main", paths.saved);
        const auto legacy = RenpyBank(paths);
        if (SafeBankBelow(game, paths.saved) && (!Directory(paths.saved) || !HasRenpySave(paths.saved)) &&
            !legacy.empty() && SafeBankBelow(user, legacy) && Directory(legacy) && HasRenpySave(legacy, false)) {
            result.for_export.at("main").root = legacy;
            result.migration_sources.emplace("main", legacy);
        }
#else
        AddBank(result, "main", paths.saved, RenpyBank(paths), LegacyBank::ReadWrite);
#endif
    } else if (runtime == "tyranoscript") {
        const auto local = paths.saved / runtime;
        auto legacy = paths.Legacy("tyrano_saves/" + PortableProjectHash(game, user));
        const std::vector<std::string> files{std::string(kTyranoStorage)};
        if (godot.empty()) {
            AddBank(result, "main", local, legacy, LegacyBank::MoveForward, files);
            if (!PopulatedSaveBank(game, local) && !legacy.empty() && SafeBankBelow(user, legacy) &&
                !CommittedTyranoStorage(legacy).empty()) {
                result.for_export.at("main").root = legacy;
            }
        } else if (PopulatedSaveBank(game, local)) {
            AddBank(result, "main", local, {}, LegacyBank::ReadOnly, files);
        } else {
            bool committed = SafeBankBelow(user, legacy) && !CommittedTyranoStorage(legacy).empty();
            if (!committed) {
                const auto original = godot / "tyrano_saves" / PortableProjectHash(game, godot);
                if (SafeBankBelow(godot, original) && !CommittedTyranoStorage(original).empty()) {
                    legacy = original;
                    godot_migration_bank = original;
                    committed = true;
                }
            }
            AddBank(result, "main", local, legacy, LegacyBank::MoveForward, files);
            result.for_export.at("main").root = committed ? legacy : local;
        }
    } else if (runtime == "yuris") {
        const auto legacy = YurisLegacyBank(paths, request);
        AddBank(result, "main", paths.saved, legacy, LegacyBank::ReadWrite);
#if defined(__APPLE__)
        if (!godot.empty() && SafeBankBelow(game, paths.saved)) {
            auto &exporting = result.for_export.at("main");
            // Keep archives that contain the old marker readable. New exports omit it.
            exporting.exclude.emplace_back(kYurisMigrationMarker);
            if (YurisBankIsUninitialized(paths.saved) && (SafeBankBelow(paths.user, legacy) || SafeBankBelow(godot, legacy)) &&
                YurisBankHasSaveFiles(legacy) == true) {
                exporting.root = legacy;
                result.for_restore.at("main").root = paths.saved;
                result.migration_sources.emplace("main", legacy);
                if (Within(godot, legacy)) godot_migration_bank = legacy;
            }
        }
#endif
    } else if (runtime == "majiro") {
        const auto writable = MajiroSaveRoot(game, user, request.managed_library);
        if (!writable.empty()) {
#if defined(__APPLE__)
            if (!godot.empty()) {
                AddAppleMajiroBank(result, paths, godot, writable, request, godot_migration_bank);
            } else
#endif
            {
                const auto local = writable / "savedata";
                const auto absolute = MajiroSaveRoot(game, user);
                const auto legacy = writable == absolute ? fs::path{} : absolute / "savedata";
                if (Directory(legacy) || Directory(local)) {
                    AddBank(result, "main", local, legacy, LegacyBank::MoveForward);
                } else {
                    auto portable = MajiroPortableFiles(paths);
                    AddBank(result, "main", local, portable.empty() ? legacy : paths.saved, LegacyBank::MoveForward);
                    if (!portable.empty()) result.for_export.at("main").files = std::move(portable);
                }
            }
        }
    } else if (runtime == "kaguya") {
        const auto key = "kaguya/" + SaveDigest(game.generic_u8string());
        auto legacy = paths.Legacy(key);
        auto writable = legacy;
        std::string prior_key;
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
        std::error_code error;
        const auto canonical = fs::weakly_canonical(game, error);
        const auto identity = error ? std::string{} : ManagedGameIdentity(canonical, request.managed_library);
        if (!identity.empty()) {
            writable = paths.Legacy("kaguya/" + SaveDigest(identity));
            const auto prior = PriorIosManagedPath(request.prior_game_root, identity);
            if (!prior.empty()) {
                prior_key = "kaguya/" + SaveDigest(prior);
                auto bank = paths.Legacy(prior_key);
                if (!PopulatedSaveBank(user, writable) && !PopulatedSaveBank(user, legacy) &&
                    PopulatedSaveBank(user, bank)) legacy = std::move(bank);
            }
        }
#endif
        if (!godot.empty() && !PopulatedSaveBank(user, writable) && !PopulatedSaveBank(user, legacy)) {
            for (const auto &candidate : {key, prior_key}) {
                if (candidate.empty()) continue;
                const auto original = godot / fs::u8path(candidate);
                if (PopulatedSaveBank(godot, original)) {
                    legacy = original;
                    godot_migration_bank = original;
                    break;
                }
            }
        }
        if (writable != legacy) {
            AddBank(result, "main", writable, legacy, LegacyBank::MoveForward);
            // Export the same source that will initialize an empty destination on launch.
            const auto &base = godot_migration_bank.empty() ? user : godot;
            if (!PopulatedSaveBank(user, writable) && PopulatedSaveBank(base, legacy)) {
                result.for_export.at("main").root = legacy;
            }
        } else {
            AddBank(result, "main", writable);
        }
    } else if (runtime == "systemc") {
        const auto writable = SystemCWritableRoot(paths, godot, request);
        const auto legacy = writable.empty() ? fs::path{} : writable / "systemc";
        if (!godot.empty() && Within(godot, legacy)) {
            // Let playback import the old bank, and keep restores local to the game.
            godot_migration_bank = legacy;
            AddBank(result, "main", paths.saved, legacy, LegacyBank::MoveForward);
        } else {
            AddBank(result, "main", paths.saved, legacy, LegacyBank::ReadWrite);
        }
    } else if (runtime == "siglus") {
        AddBank(result, "main", SiglusSaveDirectory(game));
    } else if (runtime == "avg32" || runtime == "uk2") {
        AddBank(result, "main", paths.saved / runtime);
    } else if (runtime == "reallive") {
        AddBank(result, "main", game / "savedata_rs");
    } else if (runtime == "onscripter") {
#if defined(__APPLE__)
        if (const auto storage = ResolveAppleOnsStorage(request)) {
            if (storage->target.empty()) return {{}, {}, "unsafe_path", "unsafe_path"};
            AddBank(result, "main", storage->target);
            return result;
        }
#endif
        const auto prefix = OnsSaveDirectoryPrefix(game);
        AddBank(result, "main", paths.saved,
                ExistingLegacyKey(user, prefix, Fnv(game.generic_u8string(), kLegacyFnvOffset), 16), LegacyBank::ReadWrite);
    } else if (runtime == "catsystem2") {
        const auto storage = ResolveCatSystem2SaveStorage(game, user, AppleGodotUserRoot(user));
        std::error_code error;
        if (fs::is_symlink(fs::symlink_status(paths.saved, error))) {
            return {{}, {}, "unsafe_path", "unsafe_path"};
        }
        // An existing file in place of savedata forces the same bank as playback.
        if (!storage.fallback.empty() && !Directory(paths.saved) && !SafeBankBelow(game, paths.saved)) {
            AddBank(result, "main", storage.fallback);
            if (!storage.older.empty()) {
                result.for_export.at("main").root = storage.older;
                result.migration_sources.emplace("main", storage.older);
            }
        } else {
            const auto &existing = storage.older.empty() ? storage.fallback : storage.older;
            AddBank(result, "main", paths.saved, existing, LegacyBank::ReadWrite);
        }
    } else if (runtime == "bgi") {
#if defined(__APPLE__)
        if (const auto original = AppleGodotUserRoot(user); !original.empty()) {
            return AppleBgiSaveLocations(paths, original, request);
        }
#endif
        AddBank(result, "main", paths.saved, ExistingLegacyKey(user, "bgi/", Fnv(game.generic_u8string()), 0), LegacyBank::ReadWrite);
    } else if (alice) {
        const auto identity = AliceIdentity(paths, runtime);
        if (!identity.canonical.empty()) {
            const auto local = aetherkiri::xsystem4::SelectLocalAinSaveBank(paths.saved / runtime, identity);
            fs::path source;
            if (SafeBankBelow(game, local) && !PopulatedSaveBank(game, local)) {
                for (const auto &key : {identity.canonical, identity.previous}) {
                    if (key.empty()) continue;
                    const auto relative = runtime + "/" + key;
                    const auto preview = paths.Legacy(relative);
                    const auto original = godot / fs::u8path(relative);
                    if (LegacyBankHasSaveFiles(user, {preview, {}})) {
                        source = preview;
                    } else if (!godot.empty() && LegacyBankHasSaveFiles(godot, {original, {}})) {
                        source = original;
                        godot_migration_bank = original;
                    }
                    if (!source.empty()) break;
                }
            }
            AddBank(result, "main", local, source, LegacyBank::MoveForward);
            if (!source.empty()) result.for_export.at("main").root = source;
        }
    } else if (runtime == "mages") {
        const auto profile = MagesProfile(paths);
        if (!profile.empty()) {
            const auto bank = "saves/" + profile;
            auto legacy = paths.Legacy(bank);
            if (!godot.empty() && SafeBankBelow(user, legacy) && !Directory(legacy)) {
                const auto original = godot / fs::u8path(bank);
                if (SafeBankBelow(godot, original) && Directory(original)) {
                    legacy = original;
                    godot_migration_bank = original;
                }
            }
            AddBank(result, "main", paths.saved / "mages" / fs::u8path(bank), legacy, LegacyBank::MoveForward);
        }
    } else if (runtime == "advhd") {
        AddBank(result, "main", paths.saved);
        auto &exporting = result.for_export.at("main");
        exporting.exclude.emplace_back(kAdvhdSaveMigrationMarker);
        exporting.exclude.emplace_back(kAdvhdSaveMigrationStaging);
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD) && (defined(__APPLE__) || defined(__ANDROID__))
        if (AdvhdAllowsLegacyExport(game)) {
            auto legacy = FindAdvhdHostLegacyBank(game, user);
            if (!legacy.files.empty()) exporting = std::move(legacy);
        }
#endif
    } else if (runtime == "minori" || runtime == "softpal") {
        const auto bank = paths.saved / runtime;
        AddBank(result, "main", bank);
        if (runtime == "softpal" && !Directory(bank)) result.restore_error = "launch_required";
    } else if (runtime == "rfvp") {
#if defined(__APPLE__)
        if (const auto storage = ResolveAppleRfvpStorage(request)) {
            if (storage->local.empty()) return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
            AddBank(result, "main", storage->local, storage->source, LegacyBank::MoveForward);
            if (!storage->source.empty()) result.for_export.at("main") = {storage->source, storage->files};
            if (!Directory(storage->local)) result.restore_error = "launch_required";
            return result;
        }
#endif
        const auto bank = RfvpLocation(paths, request);
        if (!bank.local.empty()) {
            game_bank_root = bank.library_root;
            AddBank(result, "main", bank.local, bank.legacy);
            if (!Directory(bank.local)) result.restore_error = "launch_required";
        }
    } else if (runtime == "nexas") {
        const auto current = InspectNexasSaveBank(game, user);
        if (!current.error.empty()) return {{}, {}, current.error, current.error};
        SaveBank bank{current.root};
        bank.exclude.emplace_back("LegacyOwner.txt");
        bank.fold_excludes = true;
        result.for_export["main"] = result.for_restore["main"] = bank;
        if (!godot.empty() && !Directory(current.root)) {
            std::set<fs::path> sources;
            const auto consider = [&](const NexasSaveBank &candidate, const fs::path &base) {
                if (!candidate.error.empty() || candidate.root == current.root) return;
                bank.root = candidate.root;
                if (LegacyBankHasSaveFiles(base, bank, true)) sources.insert(candidate.root);
            };
            consider(InspectNexasSaveBank(game, godot), godot);
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
            std::error_code error;
            const auto identity = ManagedGameIdentity(fs::canonical(game, error), request.managed_library);
            if (!error && !identity.empty()) {
                auto prior = PriorIosManagedPath(request.prior_game_root, identity);
                if (!prior.empty()) {
                    // The provider hashed weakly_canonical(), which resolves /var to /private/var on iOS.
                    if (prior.compare(0, 5, "/var/") == 0) prior = "/private" + prior;
                    for (const auto &base : {user, godot})
                        consider(InspectNexasSaveBankForPath(fs::u8path(prior), base), base);
                }
            }
#endif
            if (sources.size() > 1) return {{}, {}, "ambiguous_save_location", "ambiguous_save_location"};
            if (!sources.empty()) {
                bank.root = *sources.begin();
                result.for_export["main"] = bank;
                result.migration_sources["main"] = godot_migration_bank = bank.root;
            }
        }
    } else if (runtime == "wa2") {
        std::vector<std::string> saves{"save_Q.sav"};
        for (int slot = 0; slot < 100; ++slot) {
            saves.push_back(std::string(slot < 10 ? "save_0" : "save_") + std::to_string(slot) + ".sav");
        }
        AddBank(result, "main", game, {}, LegacyBank::ReadOnly, saves);
        const auto legacy = Wa2LegacyFlagsBank(paths, godot);
        if (!godot.empty() && legacy == godot / "wa2") godot_migration_bank = legacy;
        AddBank(result, "flags", paths.saved / runtime, legacy, LegacyBank::MoveForward, {"sysflags.bin"});
    } else {
        AddBank(result, "main", paths.saved);
    }
    const auto valid = [&](const SaveBanks &banks) {
        return std::all_of(banks.begin(), banks.end(), [&](const auto &entry) {
            const auto &bank = entry.second.root;
            if (Within(game_bank_root, bank)) return SafeBankBelow(game_bank_root, bank);
            if (SafeBankBelow(user, bank)) return true;
            return !godot.empty() && SafeBankBelow(godot, bank);
        });
    };
    if (!valid(result.for_export)) {
        result.export_error = "unsafe_path";
        result.for_export.clear();
    }
    if (!valid(result.for_restore)) {
        result.restore_error = "unsafe_path";
        result.for_restore.clear();
    }
    for (const auto &entry : result.migration_sources) {
        if (SafeBankBelow(user, entry.second)) continue;
        if (runtime == "majiro" && entry.second == paths.saved && SafeBankBelow(game, entry.second)) continue;
        if (!godot_migration_bank.empty() && entry.second == godot_migration_bank &&
            SafeBankBelow(godot, entry.second)) continue;
        result.restore_error = "unsafe_path";
    }
    if (result.for_export.empty() && result.export_error.empty()) result.export_error = "save_location_unavailable";
    if (result.for_restore.empty() && result.restore_error.empty()) result.restore_error = "save_location_unavailable";
    return result;
}
} // namespace aether::native_host
