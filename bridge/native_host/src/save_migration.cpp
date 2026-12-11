#include "aether/native_host/save_locations.h"
#include "aether/native_host/ons_save_bank.h"

#include "alice_save_storage.h"
#include "archive_publish.h"
#include "bgi_save_storage.h"
#include "majiro_save_path.h"
#include "ons_save_migration.h"
#include "renpy_save_storage.h"
#include "rfvp_save_migration.h"
#include "tyrano_save_storage.h"
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
#include "save_archive_internal.h"
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC)
#include "aether/native_host/systemc_save_bank.h"
#endif
#endif

#include <algorithm>
#include <cerrno>
#include <fstream>
#include <stdexcept>
#include <sys/file.h>


namespace aether::native_host {
#if defined(__linux__) && !defined(__ANDROID__)
std::filesystem::path RenpyLegacySaveRoot(const std::filesystem::path &game_root,
                                         const std::filesystem::path &user_root);
#endif

namespace {
namespace fs = std::filesystem;

constexpr auto kYurisMarker = ".aether-yuris-migrated";

class MigrationStage {
public:
    explicit MigrationStage(const fs::path &parent, const char *pattern = ".aether-save-stage-XXXXXX")
        : path_((parent / pattern).native()) {
        if (mkdtemp(path_.data()) == nullptr) path_.clear();
    }
    ~MigrationStage() {
        if (path_.empty()) return;
        std::error_code error;
        fs::remove_all(path_, error);
    }
    const std::string &Path() const { return path_; }
    void Keep() { path_.clear(); }
private:
    std::string path_;
};

bool CopyLegacyFile(const fs::path &source, const fs::path &target) {
    std::error_code error;
    const auto status = fs::symlink_status(source, error);
    if (error == std::errc::no_such_file_or_directory || fs::is_symlink(status)) return true;
    if (error) return false;
    if (!fs::is_regular_file(status)) return true;
    fs::create_directories(target.parent_path(), error);
    return !error && fs::copy_file(source, target, fs::copy_options::none, error);
}

bool CopyLegacyTree(const fs::path &source, const fs::path &destination, const SaveBank &bank,
                    std::string_view migration_marker, bool writable_copies = false) {
    std::error_code error;
    for (fs::recursive_directory_iterator it(source, error), end; !error && it != end; it.increment(error)) {
        const auto relative = it->path().lexically_relative(source);
        const auto first = relative.begin()->u8string();
        const auto file = relative.filename().u8string();
        if (file.compare(0, kStagePrefix.size(), kStagePrefix) == 0 ||
            bank.excludes(first)) {
            it.disable_recursion_pending();
            continue;
        }
        const bool yuris = migration_marker == kYurisMarker;
        if (!yuris && (file == migration_marker || IsSaveMetadata(file) ||
            (migration_marker == kRenpyMarker && file.compare(0, kWriteProbePrefix.size(), kWriteProbePrefix) == 0))) continue;
        const auto status = it->symlink_status(error);
        if (error) return false;
        const auto target = destination / relative;
        if (yuris) {
            if (fs::is_symlink(status)) continue;
            if (!fs::is_directory(status) && (file == migration_marker || IsSystemSaveMetadata(file))) continue;
            if (it.depth() == 0 && file == "cache" && fs::is_directory(status)) {
                it.disable_recursion_pending();
                continue;
            }
            std::error_code target_error;
            if (fs::is_symlink(fs::symlink_status(target, target_error)) ||
                (target_error && target_error != std::errc::no_such_file_or_directory)) return false;
        }
        if (fs::is_directory(status)) {
            fs::create_directories(target, error);
            if (error) return false;
        } else if (!CopyLegacyFile(it->path(), target)) {
            return false;
        } else if ((yuris || writable_copies) && fs::is_regular_file(status)) {
            fs::permissions(target, fs::perms::owner_write, fs::perm_options::add, error);
            if (error) return false;
        }
    }
    return !error;
}

bool CopyLegacy(const fs::path &source, const fs::path &destination,
                const SaveBank &bank, std::string_view runtime) {
    std::error_code error;
    const auto status = fs::symlink_status(source, error);
    if (error == std::errc::no_such_file_or_directory) return true;
    if (error || !fs::is_directory(status)) return false;
    if (bank.files.empty()) {
        return CopyLegacyTree(source, destination, bank, runtime == "renpy" ? kRenpyMarker : kMarker,
                              runtime == "bgi");
    }
    for (const auto &name : bank.files) {
        auto from = source / fs::u8path(name);
        if (runtime == "tyranoscript" && name == kTyranoStorage) {
            const auto committed = CommittedTyranoStorage(source);
            if (committed.empty()) continue;
            from = source / committed;
        }
        if (!CopyLegacyFile(from, destination / fs::u8path(name))) return false;
    }
    return true;
}

bool BringBankForward(const fs::path &source, const SaveBank &bank, std::string_view runtime,
                      const fs::path &directory = {}) {
    std::error_code error;
    const auto status = fs::symlink_status(bank.root, error);
    const bool missing = error == std::errc::no_such_file_or_directory;
    if (!missing) {
        if (error || !fs::is_directory(status)) return false;
        const bool empty = fs::is_empty(bank.root, error);
        if (error) return false;
        // Any file or directory in an existing bank makes it authoritative.
        // This includes the marker left after the user deleted all old slots.
        if (!empty) return true;
    }

    fs::create_directories(bank.root.parent_path(), error);
    if (error) return false;
    const MigrationStage stage(bank.root.parent_path());
    if (stage.Path().empty()) return false;
    auto destination = fs::path(stage.Path());
    if (!directory.empty()) {
        destination /= directory;
        if (!fs::create_directory(destination, error)) return false;
    }
    if (!CopyLegacy(source, destination, bank, runtime)) return false;
    std::ofstream marker(fs::path(stage.Path()) / kMarker, std::ios::binary);
    marker << "Aether game-local save bank 1\n";
    marker.close();
    if (!marker) return false;
    if (!missing && (!fs::remove(bank.root, error) || error)) return false;
    return aether_archive_rename_exclusive(AT_FDCWD, stage.Path().c_str(), AT_FDCWD, bank.root.c_str()) == 0;
}

bool BringSelectedBankForward(const SaveLocations &locations, std::string_view runtime) {
    const auto source = locations.migration_sources.find("main");
    if (source == locations.migration_sources.end()) return true;
    auto bank = locations.for_restore.at("main");
    // An older source can have a narrower list than the restore bank.
    const auto exporting = locations.for_export.find("main");
    if (exporting != locations.for_export.end() && exporting->second.root == source->second) {
        bank.files = exporting->second.files;
    }
    return BringBankForward(source->second, bank, runtime);
}

#if defined(__APPLE__)
bool BringKaGuYaBankForward([[maybe_unused]] const fs::path &game, const fs::path &legacy, const SaveBank &bank) {
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    std::error_code error;
    const auto status = fs::symlink_status(legacy, error);
    if (status.type() == fs::file_type::not_found) {
        const auto portable = game / "Save";
        if (fs::is_directory(fs::symlink_status(portable, error)) && !error) {
            // The provider expects this directory inside its writable bank.
            return BringBankForward(portable, bank, "kaguya", "Save");
        }
    }
#endif
    return BringBankForward(legacy, bank, "kaguya");
}
#endif

bool WritableSaveBank(const fs::path &path) {
    if (path.empty()) return false;
    std::error_code error;
    fs::create_directories(path, error);
    if (error || !fs::is_directory(fs::symlink_status(path, error))) return false;
    auto probe = (path / ".aether-save-write-XXXXXX").native();
    const int fd = mkstemp(probe.data());
    if (fd == -1) return false;
    const bool closed = close(fd) == 0;
    return unlink(probe.c_str()) == 0 && closed;
}

bool WriteMigrationMarker(const fs::path &path) {
    std::ofstream marker(path, std::ios::binary);
    marker << "Aether save migration 1\n";
    marker.close();
    return static_cast<bool>(marker);
}

bool ExchangeSaveBanks(const fs::path &left, const fs::path &right) {
#if defined(__APPLE__)
    return renameatx_np(AT_FDCWD, left.c_str(), AT_FDCWD, right.c_str(), RENAME_SWAP) == 0;
#else
    return syscall(SYS_renameat2, AT_FDCWD, left.c_str(), AT_FDCWD, right.c_str(), 2 /* RENAME_EXCHANGE */) == 0;
#endif
}

bool QlieLocalBankIsSafe(const fs::path &bank) {
    std::error_code error;
    for (fs::recursive_directory_iterator entry(bank, error), end; !error && entry != end; entry.increment(error)) {
        const auto status = entry->symlink_status(error);
        if (error || (!fs::is_regular_file(status) && !fs::is_directory(status))) return false;
    }
    return !error;
}

bool PrepareSelectedQlieBank(const SaveLocations &locations) {
    if (!locations.restore_error.empty()) return false;
    const auto &bank = locations.for_restore.at("main");
    std::error_code error;
    const bool exists = fs::is_directory(bank.root, error);
    if (exists && !QlieLocalBankIsSafe(bank.root)) return false;

    const auto source = locations.migration_sources.find("main");
    if (source == locations.migration_sources.end()) {
        return BringBankForward({}, bank, "qlie") && WritableSaveBank(bank.root);
    }
    const auto &legacy = source->second;
    if (!exists || !HasSaveBankMarker(legacy.parent_path() / kQlieLegacyBankMarker)) {
        return BringBankForward(legacy, bank, "qlie") && WritableSaveBank(bank.root);
    }
    if (HasSaveBankMarker(bank.root / kMarker)) return WritableSaveBank(bank.root);

    // The marked fallback can contain newer slots than the local game.
    // Atomically replace the bank and keep the displaced slots for recovery.
    MigrationStage backup(bank.root.parent_path(), ".aether-save-backup-XXXXXX");
    if (backup.Path().empty()) return false;
    const auto staging = fs::path(backup.Path());
    if (!CopyLegacy(legacy, staging, bank, "qlie") || !WriteMigrationMarker(staging / kMarker) ||
        !ExchangeSaveBanks(staging, bank.root)) return false;
    backup.Keep();
    return WritableSaveBank(bank.root);
}

bool HasYurisMarker(const fs::path &directory) {
    std::error_code error;
    return fs::is_regular_file(fs::symlink_status(directory / kYurisMarker, error));
}

bool MarkYurisBank(const fs::path &local) {
    const MigrationStage stage(local);
    if (stage.Path().empty()) return false;
    const auto marker = fs::path(stage.Path()) / kYurisMarker;
    return WriteMigrationMarker(marker) &&
        aether_archive_rename_exclusive(AT_FDCWD, marker.c_str(), AT_FDCWD, (local / kYurisMarker).c_str()) == 0;
}

bool SeedYurisBank(const fs::path &local, const fs::path &legacy) {
    std::error_code error;
    const auto status = fs::symlink_status(local, error);
    const bool missing = error == std::errc::no_such_file_or_directory;
    if (error && !missing) return false;
    const bool has_legacy = !legacy.empty() && fs::is_directory(legacy, error);
    if (error && error != std::errc::no_such_file_or_directory) return false;
    if (!missing) {
        if (!fs::is_directory(status) || !WritableSaveBank(local)) return false;
        if (HasYurisMarker(local)) return true;
        const auto has_saves = YurisBankHasSaveFiles(local);
        if (!has_saves) return false;
        if (*has_saves || !has_legacy) return MarkYurisBank(local);
    }

    MigrationStage stage(local.parent_path());
    if (stage.Path().empty()) return false;
    const auto staging = fs::path(stage.Path());
    if (!missing) {
        // Keep existing metadata and caches in the replacement. Hard links
        // keep large cached files on the same volume without copying them.
        fs::copy(local, staging, fs::copy_options::recursive | fs::copy_options::copy_symlinks |
                                 fs::copy_options::create_hard_links, error);
        if (error) return false;
    }
    if (has_legacy) {
        SaveBank bank{staging, {}, {}};
        if (!CopyLegacyTree(legacy, staging, bank, kYurisMarker)) return false;
    }
    if (!MarkYurisBank(staging)) return false;
    if (missing) {
        return aether_archive_rename_exclusive(AT_FDCWD, staging.c_str(), AT_FDCWD, local.c_str()) == 0;
    }
    if (HasYurisMarker(local)) return true;
    const auto has_saves = YurisBankHasSaveFiles(local);
    if (!has_saves) return false;
    if (*has_saves) return MarkYurisBank(local);
    fs::permissions(staging, status.permissions(), error);
    if (error || !ExchangeSaveBanks(staging, local)) return false;
    // A legacy host outside this lock may have saved during the exchange.
    if (YurisBankHasSaveFiles(staging) == false) return true;
    if (!ExchangeSaveBanks(staging, local)) {
        stage.Keep();
        return false;
    }
    return HasYurisMarker(local) || (YurisBankHasSaveFiles(local) == true && MarkYurisBank(local));
}

bool SeedYurisGameBank(const fs::path &game, const fs::path &legacy) {
    const int fd = open(game.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd == -1) return false;
    const bool ready = flock(fd, LOCK_EX) == 0 && SeedYurisBank(game / "savedata", legacy);
    close(fd);
    return ready;
}

#if defined(__APPLE__) || defined(__linux__)
bool RetainRenpyMetadata(const fs::path &local, const fs::path &staged) {
    std::error_code error;
    for (fs::recursive_directory_iterator it(local, error), end; !error && it != end; it.increment(error)) {
        const auto name = it->path().filename().native();
        if (name.compare(0, kStagePrefix.size(), kStagePrefix) == 0) {
            it.disable_recursion_pending();
            continue;
        }
        if (name.compare(0, kWriteProbePrefix.size(), kWriteProbePrefix) == 0 || name == kRenpyMarker) continue;
        const auto target = staged / it->path().lexically_relative(local);
        const auto status = it->symlink_status(error);
        if (error) return false;
        if (fs::is_directory(status)) {
            fs::create_directory(target, error);
        } else if (fs::is_symlink(status)) {
            fs::copy_symlink(it->path(), target, error);
        } else if (fs::is_regular_file(status) && IsSaveMetadata(name)) {
            fs::copy_file(it->path(), target, fs::copy_options::none, error);
        } else {
            return false;
        }
        if (error) return false;
    }
    return !error;
}

bool SeedRenpyBank(const fs::path &source, const fs::path &destination) {
    if (HasRenpySave(destination)) return true;
    if (source.empty() || !HasRenpySave(source)) {
        const MigrationStage stage(destination);
        if (stage.Path().empty()) return false;
        const auto marker = fs::path(stage.Path()) / kRenpyMarker;
        return WriteMigrationMarker(marker) &&
            aether_archive_rename_exclusive(AT_FDCWD, marker.c_str(), AT_FDCWD,
                                           (destination / kRenpyMarker).c_str()) == 0;
    }

    MigrationStage stage(destination.parent_path());
    if (stage.Path().empty()) return false;
    const auto staging = fs::path(stage.Path());
    if (!CopyLegacy(source, staging, {destination, {}}, "renpy")) return false;
    if (!RetainRenpyMetadata(destination, staging)) return HasRenpySave(destination);
    std::error_code error;
    for (fs::recursive_directory_iterator it(staging, error), end; !error && it != end; it.increment(error)) {
        if (fs::is_regular_file(it->symlink_status(error))) {
            fs::permissions(it->path(), fs::perms::owner_write, fs::perm_options::add, error);
        }
        if (error) return false;
    }
    if (error || !WriteMigrationMarker(staging / kRenpyMarker)) return false;
    if (HasRenpySave(destination)) return true;
    const auto permissions = fs::status(destination, error).permissions();
    if (error) return false;
    fs::permissions(staging, permissions, error);
    if (error) return false;
    // Publish the complete bank and its signing material together. Filesystems
    // without atomic exchange can continue using the original writable bank.
    if (!ExchangeSaveBanks(staging, destination)) return false;
    if (!HasRenpySave(staging) || ExchangeSaveBanks(staging, destination)) return true;
    // Godot outside this lock populated the old bank while it was staged.
    // Keep those files if the reverse exchange cannot complete.
    stage.Keep();
    return false;
}

bool PrepareRenpyBank(const fs::path &path, const fs::path &source) {
    if (path.empty()) return false;
    const auto parent = path.parent_path();
    std::error_code error;
    fs::create_directories(parent, error);
    if (error) return false;
    const int fd = open(parent.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd == -1) return false;
    const bool ready = flock(fd, LOCK_EX) == 0 && WritableSaveBank(path) && SeedRenpyBank(source, path);
    close(fd);
    return ready;
}
#endif

#if defined(__APPLE__)
bool BringOnsSavesForward(const AppleOnsStorage &storage) {
    if (storage.target.empty()) return false;
    SaveArchiveFiles files;
    if (!FindMissingOnsSaveFiles(storage.target, storage.sources, files)) return false;
    if (files.empty()) return true;
    if (!WritableSaveBank(storage.target)) return false;
    const MigrationStage stage(storage.target);
    if (stage.Path().empty()) return false;
    for (const auto &[name, source] : files) {
        const auto file = fs::u8path(name);
        const auto staged = fs::path(stage.Path()) / file;
        if (!CopyLegacyFile(source, staged)) return false;
        std::error_code error;
        if (!fs::is_regular_file(fs::symlink_status(staged, error))) {
            if (error == std::errc::no_such_file_or_directory) continue;
            return false;
        }
        const auto destination = storage.target / file;
        if (aether_archive_rename_exclusive(AT_FDCWD, staged.c_str(), AT_FDCWD, destination.c_str()) != 0 &&
            errno != EEXIST) return false;
    }
    return true;
}

#endif

#if defined(__APPLE__) || defined(__ANDROID__)
bool PrepareSelectedRenpyBank(const SaveLocations &locations) {
    const auto bank = locations.for_restore.find("main");
    if (!locations.restore_error.empty() || bank == locations.for_restore.end()) return false;
    const auto source = locations.migration_sources.find("main");
    if (source == locations.migration_sources.end()) return WritableSaveBank(bank->second.root);
    std::error_code error;
    return fs::is_directory(fs::symlink_status(source->second, error)) &&
        PrepareRenpyBank(bank->second.root, source->second);
}
#endif

} // namespace

#if defined(__APPLE__)
fs::path PrepareAppleBgiWritableRoot(const SaveLocationRequest &request) {
    const auto locations = ResolveSaveLocations(request);
    if (!locations.restore_error.empty() || !BringSelectedBankForward(locations, request.runtime)) return {};
    return request.user_root;
}

fs::path StageAppleRfvpSaves(const SaveLocationRequest &request, const fs::path &cache) {
    const auto storage = ResolveAppleRfvpStorage(request);
    if (!storage || storage->local.empty() || storage->source == storage->preview ||
        (storage->source.empty() && storage->preview_safe)) return {};

    MigrationStage stage(cache);
    if (stage.Path().empty()) throw std::runtime_error("Could not stage RFVP legacy saves.");
    const auto root = fs::path(stage.Path());
    // RFVP opens the selected HCB before it copies this legacy input into savedata.
    const auto bank = root / "rfvp" / storage->preview.filename();
    if (!storage->source.empty() && !CopyLegacy(storage->source, bank, {bank, storage->files}, "rfvp")) {
        throw std::runtime_error("Could not stage RFVP legacy saves.");
    }
    stage.Keep();
    return root;
}

fs::path PrepareAppleOnsWritableRoot(const SaveLocationRequest &request) {
    const auto storage = ResolveAppleOnsStorage(request);
    if (storage && !BringOnsSavesForward(*storage)) return {};
    return request.user_root;
}
#endif

fs::path PrepareWa2SystemFlags(const fs::path &game_root, const fs::path &user_root) {
    const auto locations = ResolveSaveLocations({game_root, user_root, "wa2"});
    if (!locations.restore_error.empty()) return {};
    const auto bank = locations.for_restore.find("flags");
    const auto source = locations.migration_sources.find("flags");
    if (bank == locations.for_restore.end() || source == locations.migration_sources.end() ||
        !BringBankForward(source->second, bank->second, "wa2")) return {};
    return bank->second.root;
}

fs::path PrepareTyranoStorage(const fs::path &game_root, const fs::path &user_root) {
    const auto locations = ResolveSaveLocations({game_root, user_root, "tyranoscript"});
    if (!locations.restore_error.empty()) return {};
    const auto bank = locations.for_restore.find("main");
    const auto source = locations.migration_sources.find("main");
    if (bank == locations.for_restore.end() || user_root.empty()) return {};
    if (source != locations.migration_sources.end() && !BringBankForward(source->second, bank->second, "tyranoscript")) {
        return {};
    }
    return bank->second.root / kTyranoStorage;
}

#if defined(__APPLE__)
fs::path PrepareAppleRenpyStorage(const SaveLocationRequest &request) {
    const auto locations = ResolveSaveLocations(request);
    if (!PrepareSelectedRenpyBank(locations)) return {};
    return locations.for_restore.at("main").root;
}
#elif defined(__ANDROID__)
fs::path PrepareAndroidRenpyStorage(const SaveLocationRequest &request) {
    const auto locations = ResolveSaveLocations(request);
    if (PrepareSelectedRenpyBank(locations)) return locations.for_restore.at("main").root;
    const auto source = locations.migration_sources.find("main");
    if (locations.restore_error.empty() && source != locations.migration_sources.end() &&
        WritableSaveBank(source->second)) return source->second;
    return {};
}
#endif

fs::path PrepareYurisWritableRoot(const SaveLocationRequest &request) {
    if (!request.game_root.is_absolute()) return {};
    const auto legacy = YurisLegacySaveRoot(request);
    std::error_code error;
    const auto game = fs::canonical(request.game_root, error);
    if (error) return legacy;
    return SeedYurisGameBank(game, legacy) ? game / "savedata" : legacy;
}

#if defined(__linux__) && !defined(__ANDROID__)
fs::path PrepareRenpyStorage(const fs::path &game_root, const fs::path &user_root,
                            const fs::path &godot_user_root) {
    const auto godot = RenpyLegacySaveRoot(game_root, godot_user_root);
    const auto standalone = RenpyLegacySaveRoot(game_root, user_root);
    std::error_code error;
    const bool exists_standalone = fs::is_directory(standalone, error);
    const auto existing = exists_standalone && HasRenpySave(standalone) ? standalone :
                          fs::is_directory(godot, error) ? godot : fs::path{};
    const auto game_directory = fs::canonical(game_root, error);
    const auto local = game_directory / "savedata";
    if (!error && PrepareRenpyBank(local, existing)) return local;
    if (WritableSaveBank(existing)) return existing;
    if (godot != existing && PrepareRenpyBank(godot, existing)) return godot;
    // Copy a readable, read-only bank to the other writable data root.
    if (standalone != existing && PrepareRenpyBank(standalone, existing)) return standalone;
    return {};
}
#endif

fs::path PrepareQlieSaveDirectory(const SaveLocationRequest &request) {
    std::error_code error;
    const auto game = fs::canonical(request.game_root, error);
    if (error) return {};
    const int fd = open(game.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd == -1) return {};
    fs::path path;
    if (flock(fd, LOCK_EX) == 0) {
        const auto locations = ResolveSaveLocations(request);
        if (PrepareSelectedQlieBank(locations)) path = locations.for_restore.at("main").root;
    }
    close(fd);
    return path;
}

fs::path PrepareNexasWritableRoot(const SaveLocationRequest &request) {
    const auto locations = ResolveSaveLocations(request);
    // Only actual playback may make the provider's first-game ownership decision.
    if (locations.restore_error == "ambiguous_save_location") return request.user_root;
    if (!locations.restore_error.empty() || !BringSelectedBankForward(locations, "nexas")) return {};
    return request.user_root;
}

fs::path PrepareMagesWritableRoot(const fs::path &game_root, const fs::path &user_root) {
    const auto locations = ResolveSaveLocations({game_root, user_root, "mages"});
    if (!locations.restore_error.empty()) return {};
    const auto bank = locations.for_restore.find("main");
    const auto source = locations.migration_sources.find("main");
    if (bank == locations.for_restore.end() || source == locations.migration_sources.end()) return {};
    const auto writable = bank->second.root.parent_path().parent_path();

    // Impacto opens its generated files as well as saves below this directory.
    std::error_code error;
    if (fs::exists(writable, error)) {
        for (fs::recursive_directory_iterator it(writable, error), end; !error && it != end; it.increment(error)) {
            const auto status = it->symlink_status(error);
            if (error || (!fs::is_directory(status) && !fs::is_regular_file(status))) return {};
        }
    }
    if (error || !BringBankForward(source->second, bank->second, "mages")) return {};
    return writable;
}

fs::path PrepareAliceWritableRoot(const SaveLocationRequest &request) {
    if (!IsAliceSaveRuntime(request.runtime)) return {};
    const auto locations = ResolveSaveLocations(request);
    const auto bank = locations.for_restore.find("main");
    if (!locations.restore_error.empty() || bank == locations.for_restore.end()) return {};
    const auto source = locations.migration_sources.find("main");
    if (source != locations.migration_sources.end() && !BringBankForward(source->second, bank->second, request.runtime)) {
        return {};
    }
    if (!WritableSaveBank(bank->second.root)) return {};
    // Providers append their runtime and game identity to the writable root.
    return bank->second.root.parent_path().parent_path();
}

fs::path PrepareMajiroWritableRoot(const fs::path &game_root, const fs::path &user_root,
                                   const fs::path &managed_library) {
    return PrepareMajiroWritableRoot({game_root, user_root, "majiro", {}, {}, {}, {}, managed_library});
}

fs::path PrepareMajiroWritableRoot(const SaveLocationRequest &request) {
    const auto locations = ResolveSaveLocations(request);
    if (!locations.restore_error.empty()) return {};
    const auto bank = locations.for_restore.find("main");
    if (bank == locations.for_restore.end()) return {};
    if (!BringSelectedBankForward(locations, "majiro")) return {};
    return bank->second.root.parent_path();
}

#if defined(__APPLE__)
fs::path PrepareKaGuYaWritableRoot(const SaveLocationRequest &request) {
    const auto locations = ResolveSaveLocations(request);
    const auto bank = locations.for_restore.find("main");
    if (!locations.restore_error.empty() || bank == locations.for_restore.end()) return {};
    const auto source = locations.migration_sources.find("main");
    if (source != locations.migration_sources.end() &&
        !BringKaGuYaBankForward(request.game_root, source->second, bank->second)) return {};
    return bank->second.root;
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
SaveArchiveResult ExportGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                       const fs::path &output) {
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC)
    if (request.runtime == "systemc") {
        std::string encoding;
#if defined(__APPLE__) || defined(__ANDROID__)
        encoding = StandaloneSystemCScriptEncoding(request.game_root.u8string().c_str(),
                                                   request.user_root.u8string());
#endif
        const auto selected = ResolveNativeSystemCExport(request, encoding);
        if (!selected.error.empty()) return {std::string(selected.error)};
        SaveArchiveFiles overlay;
        for (const auto &[name, source] : selected.files) overlay.emplace("main/" + name, source);
        return ExportSaveArchiveWithOverlay(title, request.runtime, {{"main", {selected.root}}}, output, overlay);
    }
#endif
    const auto locations = ResolveSaveLocations(request);
    if (!locations.export_error.empty()) return {locations.export_error};
#if defined(__APPLE__)
    if (request.runtime == "onscripter") {
        if (const auto storage = ResolveAppleOnsStorage(request)) {
            if (storage->target != locations.for_export.at("main").root) return {"save_location_changed"};
            SaveArchiveFiles files;
            if (!FindMissingOnsSaveFiles(storage->target, storage->sources, files)) return {"read_failed"};
            SaveArchiveFiles overlay;
            for (auto &[name, source] : files) overlay.emplace("main/" + name, std::move(source));
            return ExportSaveArchiveWithOverlay(title, request.runtime, locations.for_export, output, overlay);
        }
    }
#endif
    return ExportSaveArchiveWithOverlay(title, request.runtime, locations.for_export, output,
                                        locations.export_overlay);
}

SaveArchiveResult RestoreGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                        const fs::path &input, const fs::path &backup) {
    const auto locations = ResolveSaveLocations(request);
    if (!locations.restore_error.empty()) return {locations.restore_error};
    SaveArchiveFiles backup_overlay;
    const auto prepare = [&]() -> std::string {
        const auto current = ResolveSaveLocations(request);
        if (!current.restore_error.empty()) return current.restore_error;
        // A bank may have appeared or disappeared while decoding the ZIP.
        // Re-resolve before choosing the migration source or touching saves.
        if (current.n2system_profile != locations.n2system_profile) return "save_location_changed";
        for (const auto &[id, bank] : locations.for_restore) {
            const auto selected = current.for_restore.find(id);
            if (selected == current.for_restore.end() || selected->second.root != bank.root ||
                selected->second.archive_directory != bank.archive_directory) {
                return "save_location_changed";
            }
        }
        backup_overlay = current.export_overlay;
#if defined(__APPLE__)
        if (request.runtime == "yuris") {
            const auto source = current.migration_sources.find("main");
            if (source == current.migration_sources.end()) return {};
            std::error_code error;
            const auto game = fs::canonical(request.game_root, error);
            return !error && SeedYurisGameBank(game, source->second) ? "" : "write_failed";
        }
#endif
        if (request.runtime == "qlie") {
            return PrepareQlieSaveDirectory(request).empty() ? "write_failed" : "";
        }
        if (request.runtime == "majiro" || request.runtime == "rfvp") {
            return BringSelectedBankForward(current, request.runtime) ? "" : "write_failed";
        }
#if defined(__APPLE__)
        if (request.runtime == "onscripter") {
            if (const auto storage = ResolveAppleOnsStorage(request)) {
                if (storage->target != current.for_restore.at("main").root) return "save_location_changed";
                return BringOnsSavesForward(*storage) ? "" : "write_failed";
            }
        }
#endif
        for (const auto &[id, source] : current.migration_sources) {
#if defined(__APPLE__) || defined(__ANDROID__)
            if (request.runtime == "renpy") {
                return PrepareSelectedRenpyBank(current) ? "" : "write_failed";
            }
#endif
#if defined(__APPLE__)
            if (request.runtime == "kaguya") {
                if (!BringKaGuYaBankForward(request.game_root, source, current.for_restore.at(id))) return "write_failed";
                continue;
            }
#endif
            if (!BringBankForward(source, current.for_restore.at(id), request.runtime)) return "write_failed";
        }
        return {};
    };
#if defined(__ANDROID__)
    // NDK filesystem APIs do not inherit Android's Java temporary directory.
    return RestorePreparedSaveArchive(title, request.runtime, locations.for_restore, input, backup, prepare,
                                      request.user_root, backup_overlay);
#else
    return RestorePreparedSaveArchive(title, request.runtime, locations.for_restore, input, backup, prepare,
                                      {}, backup_overlay);
#endif
}
#endif
} // namespace aether::native_host
