#include "aether/native_host/save_locations.h"

#include <nlohmann/json.hpp>

#include <chrono>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>

namespace {
using nlohmann::json;

json Banks(const aether::native_host::SaveBanks &banks) {
    auto value = json::object();
    for (const auto &[id, bank] : banks) {
        value[id] = {{"path", bank.root.generic_u8string()}, {"files", bank.files}, {"exclude", bank.exclude}};
    }
    return value;
}

namespace fs = std::filesystem;
using namespace aether::native_host;

struct Fixture {
    const fs::path root = fs::temp_directory_path() /
        ("aether-native-save-location-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    Fixture() { fs::create_directory(root); }
    ~Fixture() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

void Check(bool value, std::string_view message) {
    if (!value) throw std::runtime_error(std::string(message));
}

void Put(const fs::path &file, std::string_view value) {
    fs::create_directories(file.parent_path());
    std::ofstream stream(file, std::ios::binary);
    stream << value;
    stream.close();
    Check(static_cast<bool>(stream), "write fixture");
}

std::string Read(const fs::path &path) {
    std::ifstream stream(path);
    return {std::istreambuf_iterator<char>(stream), {}};
}

void ExerciseManagedMajiro() {
    const Fixture fixture;
    const auto old_library = fixture.root / "old" / "Games";
    const auto moved_library = fixture.root / "moved" / "Games";
    const auto relative = fs::u8path(u8"Novel/シナリオ");
    const auto user = fixture.root / "user";
    const auto old_game = old_library / relative;
    const auto moved_game = moved_library / relative;
    fs::create_directories(old_game);
    fs::create_directories(moved_game);
    SaveLocationRequest old_request{old_game, user, "majiro"};
    const auto legacy = ResolveSaveLocations(old_request).for_restore.at("main").root;
    Put(legacy / "slot.sav", "old progress");
    old_request.managed_library = old_library;
    const auto before = ResolveSaveLocations(old_request);
    const auto stable = before.for_restore.at("main").root;
    Check(stable != legacy && before.for_export.at("main").root == legacy,
          "managed Majiro restores locally and exports an existing absolute-path save");
    const auto old_archive = fixture.root / "old.zip";
    Check(static_cast<bool>(ExportGameSaveArchive("Majiro", old_request, old_archive)),
          "archive the pre-existing Majiro bank before launching");

    Check(PrepareMajiroWritableRoot(old_game, user, old_library) == stable.parent_path() &&
          Read(stable / "slot.sav") == "old progress" && Read(legacy / "slot.sav") == "old progress",
          "launch migrates Majiro slots and retains the old bank");
    Put(stable / "slot.sav", "newer progress");
    SaveLocationRequest moved_request{moved_game, user, "majiro"};
    moved_request.managed_library = moved_library;
    const auto moved = ResolveSaveLocations(moved_request);
    Check(moved.for_export.at("main").root == stable && moved.for_restore.at("main").root == stable &&
          PrepareMajiroWritableRoot(moved_game, user, moved_library) == stable.parent_path() &&
          Read(stable / "slot.sav") == "newer progress",
          "relocated game root resolves the same Majiro bank for launch, export and restore");

    const auto backup = fixture.root / "pre-restore.zip";
    const auto restore = RestoreGameSaveArchive("Majiro", moved_request, old_archive, backup);
    Check(restore && restore.backed_up && Read(stable / "slot.sav") == "old progress",
          "an original-format archive can be restored after relocation");
    const auto snapshot = fixture.root / "snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("Majiro", "majiro", {{"main", {snapshot}}}, backup,
                                              fixture.root / "unused.zip")) &&
          Read(snapshot / "slot.sav") == "newer progress", "retain a backup of the newer slot before restoring");

    old_request.managed_library = moved_library;
    Check(ResolveSaveLocations(old_request).for_restore.at("main").root == legacy,
          "external games retain their path-derived save location");
    fs::create_directory_symlink(old_game, moved_library / "linked");
    const auto linked = PrepareMajiroWritableRoot(moved_library / "linked", user, moved_library);
    Check(!linked.empty() && linked != stable.parent_path(),
          "a link to an external game cannot select a managed Majiro bank");
}

void ExerciseMigration() {
    const Fixture fixture;
    const auto root = fixture.root / "game";
    const auto user = fixture.root / "user";
    Put(root / "ADISK.DAT", "archive");
    const SaveLocationRequest request{root, user, "system3"};
    const auto layout = ResolveSaveLocations(request);
    Check(layout.restore_error.empty(), "identify game-local AliceSoft path");
    const auto local = layout.for_restore.at("main").root;
    const auto legacy = layout.migration_sources.at("main");
    Put(legacy / "other.sav", "existing game progress");
    Put(legacy / "cache/image", "excluded cache");
    Put(legacy / "font-faces/font", "excluded font");
    Put(user / "busy-game" / "private", "another game");
    const auto source = fixture.root / "incoming";
    Put(source / "slot1.sav", "restored progress");
    const auto archive = fixture.root / "incoming.zip";
    const auto backup = fixture.root / "previous.zip";
    Check(static_cast<bool>(ExportSaveArchive("Game", "system3", {{"main", {source}}}, archive)),
          "build incoming archive");
    const auto rejected = RestoreGameSaveArchive("Other", request, archive, backup);
    Check(rejected.error == "different_game" && !fs::exists(local) && !fs::exists(backup),
          "invalid input has no save migration side effects");

    const auto accepted = RestoreGameSaveArchive("Game", request, archive, backup);
    Check(accepted && accepted.backed_up, "restore brings forward the old game bank and backs it up");
    Check(Read(local / "other.sav") == "existing game progress" && Read(local / "slot1.sav") == "restored progress",
          "both existing and restored slots are accessible from the game");
    Check(!fs::exists(local / "cache") && !fs::exists(local / "font-faces") &&
          !fs::exists(local / "private") && Read(legacy / "other.sav") == "existing game progress",
          "copy only scoped game saves and leave originals");
    const auto snapshot = fixture.root / "snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("Game", "system3", {{"main", {snapshot}}}, backup, fixture.root / "unused.zip")) &&
          Read(snapshot / "other.sav") == "existing game progress" && !fs::exists(snapshot / "slot1.sav"),
          "portable backup records the pre-restore state, including legacy progress");

    fs::remove(local / "other.sav");
    fs::remove(local / "slot1.sav");
    Check(static_cast<bool>(RestoreGameSaveArchive("Game", request, archive, fixture.root / "again.zip")) &&
          !fs::exists(local / "other.sav"), "retain the authoritative local bank after deleting slots");

    const auto other_root = fixture.root / "another";
    Put(other_root / "ADISK.DAT", "archive");
    fs::create_directory_symlink(fixture.root, other_root / "savedata");
    const SaveLocationRequest linked{other_root, user, "system3"};
    Check(ResolveSaveLocations(linked).restore_error == "unsafe_path" &&
          RestoreGameSaveArchive("Game", linked, archive, fixture.root / "link.zip").error == "unsafe_path",
          "reject a linked save directory instead of writing outside the authorized game");

    const auto wa2 = fixture.root / "wa2";
    const SaveLocationRequest wa2_request{wa2, user, "wa2"};
    Put(wa2 / "save_05.sav", "existing");
    Put(user / "wa2/sysflags.bin", "flags");
    Put(user / "wa2/asset.bin", "do not copy");
    const auto wa2_content = fixture.root / "wa2-incoming";
    Put(wa2_content / "save_00.sav", "new");
    const auto wa2_archive = fixture.root / "wa2.zip";
    Check(static_cast<bool>(ExportSaveArchive("WA2", "wa2", {{"main", {wa2_content}}}, wa2_archive)),
          "build portable WA2 archive without flags");
    Check(static_cast<bool>(RestoreGameSaveArchive("WA2", wa2_request, wa2_archive, fixture.root / "wa2-backup.zip")) &&
          Read(wa2 / "save_05.sav") == "existing" && Read(wa2 / "save_00.sav") == "new" &&
          Read(wa2 / "savedata/wa2/sysflags.bin") == "flags" && !fs::exists(wa2 / "savedata/wa2/asset.bin"),
          "WA2 migration copies only flags and retains unmentioned local slots");

    const auto wa2_launch = fixture.root / "wa2-launch";
    fs::create_directory(wa2_launch);
    const auto flags_path = PrepareWa2SystemFlags(wa2_launch, user);
    Check(flags_path == wa2_launch / "savedata/wa2" &&
          Read(flags_path / "sysflags.bin") == "flags" && !fs::exists(flags_path / "asset.bin"),
          "WA2 can load the game-local flags bank on its first launch");
    Put(flags_path / "sysflags.bin", "newer flags");
    Check(PrepareWa2SystemFlags(wa2_launch, user) == flags_path &&
          Read(flags_path / "sysflags.bin") == "newer flags",
          "reopening WA2 preserves newer game-local flags");

    const auto tyrano = fixture.root / "tyrano";
    fs::create_directory(tyrano);
    const SaveLocationRequest tyrano_request{tyrano, user, "tyranoscript"};
    const auto tyrano_old = ResolveSaveLocations(tyrano_request).migration_sources.at("main");
    Put(tyrano_old / "local_storage.json", "unfinished revision");
    Put(tyrano_old / "local_storage.json.bak", "last committed revision");
    Put(tyrano_old / "local_storage.json.new", "in-progress write");
    const auto tyrano_content = fixture.root / "tyrano-incoming";
    Put(tyrano_content / "local_storage.json", "imported");
    const auto tyrano_archive = fixture.root / "tyrano.zip";
    const auto tyrano_backup = fixture.root / "tyrano-backup.zip";
    Check(static_cast<bool>(ExportSaveArchive("Tyrano", "tyranoscript", {{"main", {tyrano_content}}}, tyrano_archive)),
          "build portable Tyrano archive");
    Check(static_cast<bool>(RestoreGameSaveArchive("Tyrano", tyrano_request, tyrano_archive, tyrano_backup)),
          "restore Tyrano into game-local WebView data");
    const auto tyrano_snapshot = fixture.root / "tyrano-snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("Tyrano", "tyranoscript", {{"main", {tyrano_snapshot}}}, tyrano_backup,
                                              fixture.root / "unused-tyrano.zip")) &&
          Read(tyrano_snapshot / "local_storage.json") == "last committed revision" &&
          !fs::exists(tyrano_snapshot / "local_storage.json.new"),
          "archive the AtomicFile committed value as the pre-restore backup");

    const auto tyrano_launch = fixture.root / "tyrano-launch";
    fs::create_directory(tyrano_launch);
    const auto tyrano_launch_old =
        ResolveSaveLocations({tyrano_launch, user, "tyranoscript"}).migration_sources.at("main");
    Put(tyrano_launch_old / "local_storage.json", R"({"slot":"uncommitted"})");
    Put(tyrano_launch_old / "local_storage.json.bak", R"({"slot":"committed"})");
    const auto storage = PrepareTyranoStorage(tyrano_launch, user);
    Check(storage == tyrano_launch / "savedata/tyranoscript/local_storage.json" &&
          Read(storage) == R"({"slot":"committed"})",
          "launch Tyrano with the committed game-local WebView data");
    Put(storage, R"({"slot":"newer"})");
    Check(PrepareTyranoStorage(tyrano_launch, user) == storage && Read(storage) == R"({"slot":"newer"})",
          "reopen Tyrano without overwriting newer local WebView data");
}
} // namespace


int main(int argc, char **argv) {
    using namespace aether::native_host;
    if (argc == 1) {
        try {
            ExerciseMigration();
            ExerciseManagedMajiro();
            std::cout << "native save location and migration contract passed\n";
            return 0;
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
    if (argc != 5 && argc != 6) return 2;
    const std::string_view command = argv[1];
    const SaveLocationRequest request{std::filesystem::u8path(argv[2]), std::filesystem::u8path(argv[3]),
                                      argv[4], argc == 6 ? argv[5] : ""};
    if (command != "locations") return 2;
    const auto result = ResolveSaveLocations(request);
    std::cout << json{{"export", Banks(result.for_export)}, {"restore", Banks(result.for_restore)},
                      {"export_error", result.export_error}, {"restore_error", result.restore_error}}.dump() << '\n';
}
