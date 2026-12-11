#include "aether/native_host/save_locations.h"

#include "archive_publish.h"
#include "save_archive_internal.h"

#include <algorithm>
#include <fstream>


namespace aether::native_host {
namespace {
namespace fs = std::filesystem;

constexpr auto kMarker = ".aether-local-bank-v1";
constexpr std::string_view kStagePrefix = ".aether-save-stage-";

class MigrationStage {
public:
    explicit MigrationStage(const fs::path &parent) : path_((parent / ".aether-save-stage-XXXXXX").native()) {
        if (mkdtemp(path_.data()) == nullptr) path_.clear();
    }
    ~MigrationStage() {
        if (path_.empty()) return;
        std::error_code error;
        fs::remove_all(path_, error);
    }
    const std::string &Path() const { return path_; }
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

bool CopyLegacyTree(const fs::path &source, const fs::path &destination, const SaveBank &bank) {
    std::error_code error;
    for (fs::recursive_directory_iterator it(source, error), end; !error && it != end; it.increment(error)) {
        const auto relative = it->path().lexically_relative(source);
        const auto first = relative.begin()->u8string();
        const auto file = relative.filename().u8string();
        if (file.compare(0, kStagePrefix.size(), kStagePrefix) == 0 ||
            std::find(bank.exclude.begin(), bank.exclude.end(), first) != bank.exclude.end()) {
            it.disable_recursion_pending();
            continue;
        }
        if (file == kMarker || file == ".DS_Store" || file == "Thumbs.db" || file == "desktop.ini" ||
            file == "krkr.console.log") continue;
        const auto status = it->symlink_status(error);
        if (error) return false;
        if (fs::is_directory(status)) {
            fs::create_directories(destination / relative, error);
            if (error) return false;
        } else if (!CopyLegacyFile(it->path(), destination / relative)) {
            return false;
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
    if (bank.files.empty()) return CopyLegacyTree(source, destination, bank);
    for (const auto &name : bank.files) {
        auto from = source / fs::u8path(name);
        // Android's AtomicFile backup is the last committed value.
        if (runtime == "tyranoscript" && name == "local_storage.json") {
            const auto backup = source / "local_storage.json.bak";
            if (fs::is_regular_file(fs::symlink_status(backup, error))) from = backup;
        }
        if (!CopyLegacyFile(from, destination / fs::u8path(name))) return false;
    }
    return true;
}

bool BringBankForward(const fs::path &source, const SaveBank &bank, std::string_view runtime) {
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
    if (stage.Path().empty() || !CopyLegacy(source, stage.Path(), bank, runtime)) return false;
    std::ofstream marker(fs::path(stage.Path()) / kMarker, std::ios::binary);
    marker << "Aether game-local save bank 1\n";
    marker.close();
    if (!marker) return false;
    if (!missing && (!fs::remove(bank.root, error) || error)) return false;
    return aether_archive_rename_exclusive(AT_FDCWD, stage.Path().c_str(), AT_FDCWD, bank.root.c_str()) == 0;
}

} // namespace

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
    if (bank == locations.for_restore.end() || source == locations.migration_sources.end() ||
        !BringBankForward(source->second, bank->second, "tyranoscript")) return {};
    return bank->second.root / "local_storage.json";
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

SaveArchiveResult ExportGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                       const fs::path &output) {
    const auto locations = ResolveSaveLocations(request);
    if (!locations.export_error.empty()) return {locations.export_error};
    return ExportSaveArchive(title, request.runtime, locations.for_export, output);
}

SaveArchiveResult RestoreGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                        const fs::path &input, const fs::path &backup) {
    const auto locations = ResolveSaveLocations(request);
    if (!locations.restore_error.empty()) return {locations.restore_error};
    const auto prepare = [&]() -> std::string {
        const auto current = ResolveSaveLocations(request);
        if (!current.restore_error.empty()) return current.restore_error;
        // A bank may have appeared or disappeared while decoding the ZIP.
        // Re-resolve before choosing the migration source or touching saves.
        for (const auto &[id, bank] : locations.for_restore) {
            const auto selected = current.for_restore.find(id);
            if (selected == current.for_restore.end() || selected->second.root != bank.root) {
                return "save_location_changed";
            }
        }
        for (const auto &[id, source] : current.migration_sources) {
            if (!BringBankForward(source, current.for_restore.at(id), request.runtime)) return "write_failed";
        }
        return {};
    };
    return RestorePreparedSaveArchive(title, request.runtime, locations.for_restore, input, backup, prepare);
}
} // namespace aether::native_host
