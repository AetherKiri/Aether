#include "aether/native_host/save_locations.h"

#include "aether/game_detection.h"
#include "majiro_save_path.h"
#include "path_utils.h"
#include "save_hash.h"

#if defined(AETHER_NATIVE_HOST_WITH_ADVHD) && (defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES) || defined(__ANDROID__))
#include "advhd_standalone.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
#include "runtime/ArtemisConfig.h"
#include "storage/ArtemisVfs.h"
#include "storage/Sha1.h"
#endif

#include <nlohmann/json.hpp>

#include <algorithm>
#include <array>
#include <charconv>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;
namespace detection = aether::game_detection;
using detection::paths::Extension;
using detection::paths::Join;
using detection::paths::Trim;
using Json = nlohmann::json;

constexpr uint64_t kFnvOffset = 14695981039346656037ull;
constexpr uint64_t kLegacyFnvOffset = 1469598103934665603ull;

uint64_t Fnv(std::string_view text, uint64_t value = kFnvOffset) {
    for (const unsigned char byte : text) {
        value = (value ^ byte) * 1099511628211ull;
    }
    return value;
}

std::string Hex64(uint64_t value, bool padded = true) {
    std::array<char, 16> buffer;
    const auto converted = std::to_chars(buffer.data(), buffer.data() + buffer.size(), value, 16);
    std::string result(buffer.data(), converted.ptr);
    if (padded) result.insert(0, buffer.size() - result.size(), '0');
    return result;
}

std::string GodotHex(uint64_t value, size_t width = 0) {
    const bool negative = (value >> 63) != 0;
    auto digits = Hex64(negative ? 0 - value : value, false);
    const auto size = digits.size() + (negative ? 1 : 0);
    if (width > size) digits.insert(0, width - size, '0');
    if (negative) digits.insert(digits.begin(), '-');
    return digits;
}


bool Within(const fs::path &parent, const fs::path &child) {
    const auto relative = child.lexically_relative(parent);
    return !relative.empty() && !relative.is_absolute() && *relative.begin() != "..";
}

bool Directory(const fs::path &path) {
    std::error_code error;
    return !path.empty() && fs::is_directory(path, error);
}

bool SafeBankBelow(const fs::path &anchor, const fs::path &bank) {
    if (anchor == bank) return true;
    if (!Within(anchor, bank)) return false;
    auto directory = anchor;
    for (const auto &component : bank.lexically_relative(anchor)) {
        directory /= component;
        std::error_code error;
        const auto status = fs::symlink_status(directory, error);
        if (error == std::errc::no_such_file_or_directory) return true;
        if (error || !fs::is_directory(status)) return false;
    }
    return true;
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

std::string AliceIdentity(const Paths &paths, std::string_view runtime) {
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
    uint64_t hash = kFnvOffset;
    for (const auto &[lower, name] : scripts) {
        auto file = paths.files.Open(Join(root, name));
        if (!file) return {};
        const auto count = std::min<uint64_t>(65536, file->Size());
        const auto data = file->Read(0, count);
        if (data.size() != count) return {};
        hash = Fnv(data, Fnv(std::to_string(file->Size()), Fnv(lower, hash)));
    }
    return Hex64(hash, false);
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

std::string OnsPrefix(const Paths &paths) {
    auto safe = paths.game.filename().u8string();
    for (char &c : safe) {
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              c == '-' || c == '_')) c = '_';
    }
    return safe + "-";
}

fs::path ExistingLegacyKey(const Paths &paths, const std::string &prefix, uint64_t hash, size_t width) {
    auto legacy = paths.Legacy(prefix + GodotHex(hash, width));
    if (!Directory(legacy)) {
        auto native = paths.Legacy(prefix + Hex64(hash, width != 0));
        if (Directory(native)) legacy = std::move(native);
    }
    return legacy;
}

std::string PortableProjectHash(const Paths &paths) {
    if (!paths.user.empty() && paths.game != paths.user && Within(paths.user, paths.game)) {
        return SaveDigest("user://" + paths.game.lexically_relative(paths.user).generic_u8string());
    }
    return SaveDigest(paths.game.generic_u8string());
}

fs::path RenpyBank(const Paths &paths) {
    return paths.Legacy("renpy_saves/" + PortableProjectHash(paths));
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
        }
    }
    const auto overridden = RfvpNls(request.rfvp_encoding_override, paths.files, false);
    if (!overridden.empty()) return overridden;
    const auto legacy = RfvpNls(request.rfvp_encoding, paths.files, true);
    return legacy.empty() ? "ShiftJIS" : legacy;
}

struct RfvpBank {
    fs::path local;
    fs::path legacy;
};

RfvpBank RfvpLocation(const Paths &paths, const SaveLocationRequest &request) {
    std::string launch(Trim(request.startup_script));
    if (launch.empty()) launch = request.launch_file;
    if (paths.files.Lower(Extension(launch)) != "hcb") {
        launch = detection::HcbEntry(paths.files, paths.game.generic_u8string());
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
    constexpr std::string_view separator("\0", 1);
    const auto portable = Fnv(encoding, Fnv(separator, Fnv(script.lexically_relative(root).generic_u8string(), Fnv(separator))));
    const auto legacy = Fnv(encoding, Fnv(separator, Fnv(script.generic_u8string(), Fnv(separator, Fnv(root.generic_u8string())))));
    return {paths.saved / "rfvp" / Hex64(portable), paths.Legacy("rfvp/" + Hex64(legacy))};
}

enum class LegacyBank { ReadOnly, ReadWrite, MoveForward };

fs::path AppleGodotUserRoot(const fs::path &user) {
#if defined(__APPLE__)
    const auto support = user.parent_path();
    if (user.filename() != "Aether ONS Preview" || support.filename() != "Application Support") return {};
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
    (void)user;
    return {};
#endif
}

struct CatSystem2Storage {
    fs::path writable_root;
    fs::path fallback;
    fs::path older;
};

CatSystem2Storage CatSystem2SaveStorage(const Paths &paths) {
    if (paths.user.empty()) return {};
    constexpr std::string_view bank_prefix = "catsystem2/savedata/";
    std::error_code error;
    const auto canonical = fs::weakly_canonical(paths.game, error);
    const auto identity = (error ? paths.game : canonical).u8string();
    const auto relative = std::string(bank_prefix) + Hex64(Fnv(identity, kLegacyFnvOffset));
    const auto godot = AppleGodotUserRoot(paths.user);
    for (const auto &root : {paths.user, godot}) {
        if (root.empty()) continue;
        auto bank = root / relative;
        if (SafeBankBelow(root, bank) && Directory(bank)) {
            return {root, std::move(bank), {}};
        }
    }

    // Older backup metadata used Godot's signed formatting and unexpanded path.
    const auto older = ExistingLegacyKey(paths, std::string(bank_prefix),
        Fnv(paths.game.generic_u8string(), kLegacyFnvOffset), 16);
    return {paths.user, paths.Legacy(relative),
            SafeBankBelow(paths.user, older) && Directory(older) ? older : fs::path{}};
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

void AddBank(SaveLocations &result, const std::string &name, const fs::path &local,
             const fs::path &legacy = {}, LegacyBank mode = LegacyBank::ReadOnly,
             const std::vector<std::string> &files = {}) {
    const auto &existing = !Directory(local) && Directory(legacy) ? legacy : local;
    if (!existing.empty()) result.for_export.emplace(name, SaveBank{existing, files});
    const auto &target = mode == LegacyBank::ReadWrite ? existing : local;
    if (!target.empty()) result.for_restore.emplace(name, SaveBank{target, files});
    if (mode == LegacyBank::MoveForward && !legacy.empty()) result.migration_sources.emplace(name, legacy);
}

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
void AddArtemisBank(SaveLocations &result, const Paths &paths) {
    namespace artemis = aetherinternal::artemis;
    artemis::storage::ArtemisVfs vfs;
    std::vector<uint8_t> bytes;
    artemis::runtime::ArtemisConfig config;
    if (!vfs.Mount(paths.game) || !vfs.ReadAll("system.ini", &bytes) ||
        !artemis::runtime::ArtemisConfig::Parse(std::string(bytes.begin(), bytes.end()), "WINDOWS", &config)) {
        AddBank(result, "main", paths.saved);
        return;
    }

    auto &name = config.save_path;
    std::replace(name.begin(), name.end(), '\\', '/');
    const auto configured = fs::u8path(name);
    if (name.find('\0') != name.npos || configured.has_root_path() ||
        std::any_of(configured.begin(), configured.end(), [](const auto &part) { return part == ".."; })) {
        result.export_error = result.restore_error = "unsafe_path";
        return;
    }
    const auto relative = Normalize(configured);
    if (relative.empty() || relative == ".") {
        // Root-level Artemis saves and game assets can share names and file types.
        // Keep the existing savedata exchange for older installations in this case.
        AddBank(result, "main", paths.saved);
        return;
    }

    const auto local = paths.game / relative;
    if (!SafeBankBelow(paths.game, local)) {
        result.export_error = result.restore_error = "unsafe_path";
        return;
    }
    if (paths.user.empty()) {
        AddBank(result, "main", local);
        return;
    }

    // The original provider uses a per-game application bank for these two
    // names and the application root directly for other explicit paths.
    std::string_view preference = name;
    while (preference.substr(0, 2) == "./") preference.remove_prefix(2);
    while (!preference.empty() && preference.back() == '/') preference.remove_suffix(1);
    const auto folded = paths.files.Lower(preference);
    auto base = paths.user;
    if (folded == "save" || folded == "savedata") {
        const auto identity = vfs.root().generic_u8string();
        const auto digest = artemis::storage::ComputeSha1(identity.data(), identity.size());
        constexpr std::string_view hex = "0123456789abcdef";
        std::string key;
        key.reserve(20);
        for (size_t i = 0; i < 10; ++i) {
            key.push_back(hex[digest[i] >> 4]);
            key.push_back(hex[digest[i] & 0x0f]);
        }
        base /= fs::path(".artemis-games") / key;
    }
    const auto legacy = base / relative;
    if (legacy != local && SafeBankBelow(paths.user, legacy) && Directory(legacy)) {
        AddBank(result, "main", local, legacy, LegacyBank::MoveForward);
    } else {
        AddBank(result, "main", local);
    }
}
#endif

} // namespace

fs::path CatSystem2WritableRoot(const fs::path &game_root, const fs::path &user_root) {
    const auto game = Normalize(game_root);
    const auto user = Normalize(user_root);
    if (!game.is_absolute() || !user.is_absolute()) return {};
    const auto local = game / "savedata";
    std::error_code error;
    const auto status = fs::symlink_status(local, error);
    if ((error && error != std::errc::no_such_file_or_directory) || fs::is_symlink(status)) return {};
    const auto storage = CatSystem2SaveStorage({game, user, local});
    if (!fs::is_directory(status) && !SafeBankBelow(storage.writable_root, storage.fallback)) return {};
    return storage.writable_root;
}

#if defined(AETHER_NATIVE_HOST_WITH_ADVHD) && (defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES) || defined(__ANDROID__))
std::optional<fs::path> AdvhdLegacySaveRoot(const fs::path &game_root, const fs::path &user_root) {
    std::error_code error;
    const auto game = fs::canonical(game_root, error);
    if (error || !SafeBankBelow(game, game / "savedata")) return std::nullopt;

#if defined(__ANDROID__)
    // An in-place Android upgrade can access the old Godot files directory.
    const auto godot = Normalize(user_root);
#else
    const auto godot = AppleGodotUserRoot(Normalize(user_root));
#endif
    if (!godot.is_absolute() || !Directory(godot)) return fs::path{};
    const auto id = AdvhdGameId(game);
    if (id.empty()) return fs::path{};
    const auto bank = godot / ("advhd-" + std::to_string(Fnv(id)));
    // The provider marks migration complete for every supplied root. Leave it
    // unset until the original same-container bank for this game is available.
    return SafeBankBelow(godot, bank) && Directory(bank) ? godot : fs::path{};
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

std::optional<bool> YurisBankHasSaveFiles(const fs::path &directory) {
    constexpr std::string_view stage_prefix = ".aether-save-stage-";
    constexpr std::string_view probe_prefix = ".aether-save-write-";
    std::error_code error;
    for (fs::recursive_directory_iterator it(directory, error), end; !error && it != end; it.increment(error)) {
        const auto name = it->path().filename().u8string();
        const auto status = it->symlink_status(error);
        if (error) break;
        if (name.compare(0, stage_prefix.size(), stage_prefix) == 0 ||
            (it.depth() == 0 && name == "cache" && fs::is_directory(status))) {
            it.disable_recursion_pending();
        } else if (fs::is_regular_file(status) &&
                   name.compare(0, probe_prefix.size(), probe_prefix) != 0 &&
                   name != ".DS_Store" && name != "Thumbs.db" && name != "desktop.ini" && name != "krkr.console.log") {
            if (name != ".aether-yuris-migrated" || it.depth() == 0) return true;
        }
    }
    return error ? std::nullopt : std::optional(false);
}

fs::path SystemCLegacyWritableRoot(const fs::path &game_root, const fs::path &user_root) {
    if (game_root.empty() || user_root.empty()) return {};
    return Normalize(user_root) / "systemc_games" /
        SaveDigest(Normalize(game_root).generic_u8string()).substr(0, 24);
}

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

SaveLocations ResolveSaveLocations(const SaveLocationRequest &request) {
    const auto game = Normalize(request.game_root);
    const auto user = Normalize(request.user_root);
    if (!game.is_absolute() || !Directory(game) || (!user.empty() && !user.is_absolute()) || request.runtime.empty()) {
        return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    }
    const Paths paths{game, user, game / "savedata"};
    const auto &runtime = request.runtime;
    SaveLocations result;
    if (runtime == "flash") {
        return {{}, {}, "save_location_unavailable", "save_location_unavailable"};
    }
    if (runtime == "systemnnn") {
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
        AddArtemisBank(result, paths);
#endif
    } else if (runtime == "renpy") {
        AddBank(result, "main", paths.saved, RenpyBank(paths), LegacyBank::ReadWrite);
    } else if (runtime == "tyranoscript") {
        AddBank(result, "main", paths.saved / runtime, paths.Legacy("tyrano_saves/" + PortableProjectHash(paths)),
                LegacyBank::MoveForward, {"local_storage.json"});
    } else if (runtime == "yuris") {
        AddBank(result, "main", paths.saved, YurisLegacyBank(paths, request), LegacyBank::ReadWrite);
    } else if (runtime == "majiro") {
        const auto writable = MajiroSaveRoot(game, user, request.managed_library);
        if (!writable.empty()) {
            const auto legacy = MajiroSaveRoot(game, user);
            AddBank(result, "main", writable / "savedata",
                    writable == legacy ? fs::path{} : legacy / "savedata", LegacyBank::MoveForward);
        }
    } else if (runtime == "kaguya") {
        auto legacy = paths.Legacy("kaguya/" + SaveDigest(game.generic_u8string()));
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
        if (const auto identity = ManagedGameIdentity(fs::weakly_canonical(game), request.managed_library);
            !identity.empty()) {
            const auto stable = paths.Legacy("kaguya/" + SaveDigest(identity));
            if (!Directory(stable) && !Directory(legacy)) {
                const auto prior = PriorIosManagedPath(request.prior_game_root, identity);
                if (!prior.empty()) {
                    auto bank = paths.Legacy("kaguya/" + SaveDigest(prior));
                    if (Directory(bank)) legacy = std::move(bank);
                }
            }
            AddBank(result, "main", stable, legacy, LegacyBank::MoveForward);
        } else
#endif
        {
            AddBank(result, "main", legacy);
        }
    } else if (runtime == "systemc") {
        const auto legacy = SystemCLegacyWritableRoot(game, user);
        AddBank(result, "main", paths.saved, legacy.empty() ? legacy : legacy / "systemc", LegacyBank::ReadWrite);
    } else if (runtime == "siglus" && Directory(game / "save_chs")) {
        AddBank(result, "main", game / "save_chs");
    } else if (runtime == "onscripter") {
        const auto prefix = "onscripter_saves/" + OnsPrefix(paths);
        AddBank(result, "main", paths.saved,
                ExistingLegacyKey(paths, prefix, Fnv(game.generic_u8string(), kLegacyFnvOffset), 16), LegacyBank::ReadWrite);
    } else if (runtime == "catsystem2") {
        const auto storage = CatSystem2SaveStorage(paths);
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
        AddBank(result, "main", paths.saved, ExistingLegacyKey(paths, "bgi/", Fnv(game.generic_u8string()), 0), LegacyBank::ReadWrite);
    } else if (runtime == "system3" || runtime == "xsystem35" || runtime == "xsystem4") {
        const auto key = AliceIdentity(paths, runtime);
        if (!key.empty()) {
            const auto relative = runtime + "/" + key;
            AddBank(result, "main", paths.saved / fs::u8path(relative), paths.Legacy(relative), LegacyBank::MoveForward);
        }
    } else if (runtime == "mages") {
        const auto profile = MagesProfile(paths);
        if (!profile.empty()) {
            const auto bank = "saves/" + profile;
            AddBank(result, "main", paths.saved / "mages" / fs::u8path(bank), paths.Legacy(bank), LegacyBank::MoveForward);
        }
    } else if (runtime == "minori" || runtime == "softpal") {
        const auto bank = paths.saved / runtime;
        AddBank(result, "main", bank);
        if (runtime == "softpal" && !Directory(bank)) result.restore_error = "launch_required";
    } else if (runtime == "rfvp") {
        const auto bank = RfvpLocation(paths, request);
        if (!bank.local.empty()) {
            AddBank(result, "main", bank.local, bank.legacy);
            if (!Directory(bank.local)) result.restore_error = "launch_required";
        }
    } else if (runtime == "wa2") {
        std::vector<std::string> saves{"save_Q.sav"};
        for (int slot = 0; slot < 100; ++slot) {
            saves.push_back(std::string(slot < 10 ? "save_0" : "save_") + std::to_string(slot) + ".sav");
        }
        AddBank(result, "main", game, {}, LegacyBank::ReadOnly, saves);
        AddBank(result, "flags", paths.saved / runtime, paths.Legacy("wa2"), LegacyBank::MoveForward, {"sysflags.bin"});
    } else {
        AddBank(result, "main", paths.saved);
    }
    const auto valid = [&](const SaveBanks &banks) {
        return std::all_of(banks.begin(), banks.end(), [&](const auto &entry) {
            const auto &bank = entry.second.root;
            if (Within(game, bank)) return SafeBankBelow(game, bank);
            if (SafeBankBelow(user, bank)) return true;
            const auto godot = runtime == "yuris" || runtime == "catsystem2" ? AppleGodotUserRoot(user) : fs::path{};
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
        if (!SafeBankBelow(user, entry.second)) result.restore_error = "unsafe_path";
    }
    if (result.for_export.empty() && result.export_error.empty()) result.export_error = "save_location_unavailable";
    if (result.for_restore.empty() && result.restore_error.empty()) result.restore_error = "save_location_unavailable";
    return result;
}
} // namespace aether::native_host
