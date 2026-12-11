#include "aether/native_host/save_locations.h"

#include <nlohmann/json.hpp>

#if defined(AETHER_TEST_ARTEMIS_SAVES)
#include "storage/Sha1.h"
#endif

#include <chrono>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <iterator>
#include <sstream>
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

#if defined(AETHER_TEST_ARTEMIS_SAVES)
void PutArtemisPf8(const fs::path &file, std::string config) {
    const auto append32 = [](std::string &bytes, uint32_t value) {
        for (unsigned shift = 0; shift < 32; shift += 8) bytes.push_back(static_cast<char>(value >> shift));
    };
    const std::string name = "system.ini";
    std::string index;
    append32(index, 1);
    append32(index, name.size());
    index += name;
    append32(index, 0);
    append32(index, 7 + index.size() + 8); // Header, then the two remaining fields.
    append32(index, config.size());
    const auto key = aetherinternal::artemis::storage::ComputeSha1(index.data(), index.size());
    for (size_t i = 0; i < config.size(); ++i) config[i] ^= key[i % key.size()];
    std::string archive = "pf8";
    append32(archive, index.size());
    archive += index;
    archive += config;
    Put(file, archive);
}

void ExerciseArtemis() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "game";
    const auto user = root / "application";
    const auto local = game / "Progress/Episode";
    const auto legacy = user / "Progress/Episode";
    const SaveLocationRequest request{game, user, "artemis"};
    Put(game / "system/first.iet", "[stop]");
    Put(game / "cover.png", "game asset");
    Put(game / "system.ini", "[IOS]\nSAVEPATH=Wrong\n[WINDOWS]\nSAVEPATH=./Progress\\Episode/\n");
    Put(legacy / "slot.dat", "previous Artemis slot");
    Put(legacy / "global.dat", "legacy Artemis globals");
    const auto locations = ResolveSaveLocations(request);
    Check(locations.for_export.at("main").root == legacy && locations.for_restore.at("main").root == local &&
          !fs::exists(local), "use the configured Artemis directory even before it exists");

    const auto archive = root / "previous.zip";
    const auto exported = ExportGameSaveArchive("Artemis", request, archive);
    Check(static_cast<bool>(exported) && exported.count == 2, "export only the Artemis save bank");
    const auto restored = RestoreGameSaveArchive("Artemis", request, archive, root / "previous-local.zip");
    Check(static_cast<bool>(restored) && Read(local / "slot.dat") == "previous Artemis slot" &&
          Read(local / "global.dat") == "legacy Artemis globals" && Read(game / "cover.png") == "game asset" &&
          Read(legacy / "slot.dat") == "previous Artemis slot",
          "restore to the new Artemis directory without moving legacy files or touching game assets");
    Put(local / "slot.dat", "new Artemis slot");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local,
          "prefer the populated dedicated Artemis directory");

    const auto packed = root / "packed";
    PutArtemisPf8(packed / "data.pfs", "[ANDROID]\nSAVEPATH=mobile/slots\n");
    const auto packed_bank = ResolveSaveLocations({packed, user, "artemis"}).for_restore.at("main");
    Check(packed_bank.root == packed / "mobile/slots" && !fs::exists(packed_bank.root),
          "read SAVEPATH from the PF8 config using the same platform fallback as launch");

    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=./Save/\n");
    const auto identity = game.generic_u8string();
    const auto digest = aetherinternal::artemis::storage::ComputeSha1(identity.data(), identity.size());
    std::ostringstream key;
    for (size_t i = 0; i < 10; ++i) key << std::setfill('0') << std::setw(2) << std::hex << unsigned(digest[i]);
    const auto per_game = user / ".artemis-games" / key.str() / "Save";
    Put(per_game / "gamestate", "previous per-game bank");
    Check(ResolveSaveLocations(request).for_export.at("main").root == per_game,
          "use the pinned provider's per-game application bank for the conventional Save folder");

    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=.\n");
    Check(ResolveSaveLocations(request).for_export.at("main").root == game / "savedata",
          "preserve old exchange behavior for saves written into the game root");
    fs::create_directory_symlink(root, game / "redirected");
    for (const auto *path : {"redirected/slots", "../outside", "/external"}) {
        Put(game / "system.ini", std::string("[WINDOWS]\nSAVEPATH=") + path + '\n');
        const auto invalid = ResolveSaveLocations(request);
        Check(invalid.export_error == "unsafe_path" && invalid.restore_error == "unsafe_path" &&
              invalid.for_export.empty() && invalid.for_restore.empty(),
              "reject Artemis save paths that escape or redirect the authorized game folder");
    }
}
#endif

void ExerciseCatSystem2() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "cat-game";
    const auto local = game / "savedata";
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
    fs::create_directories(game);
    const SaveLocationRequest request{game, preview, "catsystem2"};
    Check(ResolveSaveLocations(request).for_restore.at("main").root == local &&
          !fs::exists(local),
          "CatSystem2 defaults to the portable save directory without creating it");

    Put(local, "save directory obstruction");
    const auto fallback = ResolveSaveLocations(request).for_restore.at("main").root;
    const auto relative = fallback.lexically_relative(preview);
    Check(fallback.parent_path() == preview / "catsystem2/savedata" &&
          relative.filename().native().size() == 16 &&
          CatSystem2WritableRoot(game, preview) == preview,
          "an obstructed local bank selects the provider's hashed application fallback");

#if defined(__APPLE__)
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto old = godot / relative;
    Put(old / "slot0.aecs2", "existing Godot save");
    Check(CatSystem2WritableRoot(game, preview) == godot &&
          ResolveSaveLocations(request).for_export.at("main").root == old &&
          ResolveSaveLocations(request).for_restore.at("main").root == old,
          "game launch and archive operations use the same existing Apple fallback");

    Put(fallback / "slot0.aecs2", "existing preview save");
    Check(CatSystem2WritableRoot(game, preview) == preview &&
          ResolveSaveLocations(request).for_export.at("main").root == fallback,
          "an existing preview bank stays authoritative when the original bank also exists");
#endif

    // The provider hashes the canonical game path, including for folder aliases.
    const auto alias = root / "cat-alias";
    fs::create_directory_symlink(game, alias);
    Check(ResolveSaveLocations({alias, preview, "catsystem2"}).for_restore.at("main").root == fallback,
          "folder aliases share the provider's canonical CatSystem2 fallback");

    const auto older_user = root / "older-user";
    const SaveLocationRequest older_request{alias, older_user, "catsystem2"};
    const auto native_bank = ResolveSaveLocations(older_request).for_restore.at("main").root;
    uint64_t hash = 1469598103934665603ull;
    for (unsigned char byte : alias.generic_u8string()) hash = (hash ^ byte) * 1099511628211ull;
    std::ostringstream key;
    key << std::setfill('0') << std::setw(16) << std::hex << hash;
    const auto older_bank = older_user / "catsystem2/savedata" / key.str();
    Put(older_bank / "gallery.aecg", "prior gallery");
    const auto legacy = ResolveSaveLocations(older_request);
    Check(legacy.for_export.at("main").root == older_bank &&
          legacy.for_restore.at("main").root == native_bank &&
          legacy.migration_sources.at("main") == older_bank,
          "older backups remain exportable while restore uses the bank read by the provider");
    const auto archive = root / "older.zip";
    Check(static_cast<bool>(ExportGameSaveArchive("CatSystem2", older_request, archive)) &&
          static_cast<bool>(RestoreGameSaveArchive("CatSystem2", older_request, archive, root / "backup.zip")) &&
          Read(native_bank / "gallery.aecg") == "prior gallery" &&
          Read(older_bank / "gallery.aecg") == "prior gallery",
          "restore preserves the older bank and writes the original data to the provider's current bank");

    fs::remove(local);
    const auto redirect = root / "elsewhere";
    fs::create_directory(redirect);
    fs::create_directory_symlink(redirect, local);
    Check(CatSystem2WritableRoot(game, preview).empty() &&
          ResolveSaveLocations(request).restore_error == "unsafe_path" && fs::is_empty(redirect),
          "a redirected local save directory cannot be opened or restored");
    fs::remove(local);
    Put(local / "slot0.aecs2", "portable CatSystem2 save");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          ResolveSaveLocations(request).for_restore.at("main").root == local,
          "the game-local directory remains authoritative once it is present");
}

void ExerciseYuris() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto user = root / "user";
    const auto game = root / "novel";
    fs::create_directory(game);
    const auto local = game / "savedata";
    const auto legacy = YurisLegacySaveRoot({game, user, "yuris"});
    Check(legacy.parent_path() == user / "yuris" && legacy.filename().native().size() == 64,
          "YU-RIS derives a per-game legacy SHA-256 directory");
    const SaveLocationRequest request{game, user, "yuris"};
    Check(ResolveSaveLocations(request).for_export.at("main").root == local && !fs::exists(local),
          "inspecting a YU-RIS game does not create savedata");
    Put(legacy / "save00001.sd", "previous game state");
    fs::permissions(legacy / "save00001.sd", fs::perms::owner_write, fs::perm_options::remove);
    Put(legacy / "flash/cache/nested.dat", "nested files are saves");
    Put(legacy / "cache/generated", "discardable legacy resource");
    Put(legacy / ".DS_Store", "discardable source metadata");
    fs::create_symlink(legacy / "save00001.sd", legacy / "link.sd");
    Check(ResolveSaveLocations(request).for_export.at("main").root == legacy &&
          ResolveSaveLocations(request).for_restore.at("main").root == legacy,
          "the existing legacy bank is available to save exchange before launch");

    Put(local / ".DS_Store", "existing local metadata");
    Put(local / "cache/retained", "existing local resource");
    Check(PrepareYurisWritableRoot({game / ".", user, "yuris"}) == local &&
          Read(local / "save00001.sd") == "previous game state" &&
          Read(local / "flash/cache/nested.dat") == "nested files are saves" &&
          Read(local / "cache/retained") == "existing local resource" &&
          Read(local / ".DS_Store") == "existing local metadata" &&
          !fs::exists(local / "cache/generated") && !fs::is_symlink(local / "link.sd") &&
          fs::is_regular_file(local / ".aether-yuris-migrated") &&
          (fs::status(local / "save00001.sd").permissions() & fs::perms::owner_write) != fs::perms::none &&
          (fs::status(legacy / "save00001.sd").permissions() & fs::perms::owner_write) == fs::perms::none &&
          Read(legacy / "save00001.sd") == "previous game state",
          "launch migrates only eligible files and retains local metadata and source files");
    fs::remove(local / "save00001.sd");
    fs::remove_all(local / "flash");
    Check(PrepareYurisWritableRoot({game, user, "yuris"}) == local && !fs::exists(local / "save00001.sd"),
          "the original migration marker prevents deleted slots from reappearing");

    const auto other = root / "elsewhere" / game.filename();
    Put(other / "savedata/current.sd", "current game state");
    const auto other_legacy = YurisLegacySaveRoot({other, user, "yuris"});
    Put(other_legacy / "sidecar.dat", "incompatible legacy sidecar");
    Check(other_legacy != legacy && PrepareYurisWritableRoot({other, user, "yuris"}) == other / "savedata" &&
          Read(other / "savedata/current.sd") == "current game state" &&
          !fs::exists(other / "savedata/sidecar.dat"),
          "a populated local bank wins as a unit and same-name games stay isolated");

    const auto blocked = root / "blocked";
    const auto blocked_local = blocked / "savedata";
    const auto blocked_legacy = YurisLegacySaveRoot({blocked, user, "yuris"});
    fs::create_directories(blocked_local / "save00001.sd");
    Put(blocked_legacy / "another.sd", "second old slot");
    Put(blocked_legacy / "save00001.sd", "first old slot");
    Check(PrepareYurisWritableRoot({blocked, user, "yuris"}) == blocked_legacy &&
          !fs::exists(blocked_local / ".aether-yuris-migrated") &&
          !fs::exists(blocked_local / "another.sd") &&
          Read(blocked_legacy / "save00001.sd") == "first old slot",
          "an obstructed migration leaves no partial bank and opens the old one");
    fs::remove(blocked_local / "save00001.sd");
    Check(PrepareYurisWritableRoot({blocked, user, "yuris"}) == blocked_local &&
          Read(blocked_local / "save00001.sd") == "first old slot" &&
          Read(blocked_local / "another.sd") == "second old slot",
          "launch retries migration after the obstruction is removed");

    const auto linked = root / "linked";
    fs::create_directory(linked);
    fs::create_directory_symlink(local, linked / "savedata");
    const auto linked_legacy = YurisLegacySaveRoot({linked, user, "yuris"});
    Check(PrepareYurisWritableRoot({linked, user, "yuris"}) == linked_legacy,
          "a redirected local bank cannot replace the authorized save bank");

    const auto nested = root / "nested";
    const auto outside = root / "outside";
    fs::create_directories(nested / "savedata");
    fs::create_directory(outside);
    fs::create_directory_symlink(outside, nested / "savedata/.DS_Store");
    const auto nested_legacy = YurisLegacySaveRoot({nested, user, "yuris"});
    Put(nested_legacy / ".DS_Store/slot.sd", "the name does not exclude a directory");
    Check(PrepareYurisWritableRoot({nested, user, "yuris"}) == nested_legacy && fs::is_empty(outside) &&
          !fs::exists(nested / "savedata/.aether-yuris-migrated"),
          "a nested redirect cannot be followed while doing a legacy copy");

    const auto fresh = root / "fresh";
    fs::create_directory(fresh);
    Check(PrepareYurisWritableRoot({fresh, user, "yuris"}) == fresh / "savedata" &&
          fs::is_regular_file(fresh / "savedata/.aether-yuris-migrated"),
          "a writable game gets a portable bank before its first save");

#if defined(__APPLE__)
    const auto container = root / "sandbox";
    const auto support = container / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = container / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto apple_game = root / "apple-game";
    const auto apple_local = apple_game / "savedata";
    fs::create_directory(apple_game);
    const auto preview_bank = YurisLegacySaveRoot({apple_game, preview, "yuris"});
    const auto old_bank = godot / preview_bank.lexically_relative(preview);
    const SaveLocationRequest apple_request{apple_game, preview, "yuris"};
    fs::create_directories(old_bank);
    Check(ResolveSaveLocations(apple_request).for_restore.at("main").root == old_bank &&
          !fs::exists(apple_local),
          "an empty original bank remains the restore destination before first launch");
    Put(old_bank / "save00002.sd", "same sandbox old Godot save");
    Check(ResolveSaveLocations(apple_request).for_export.at("main").root == old_bank &&
          ResolveSaveLocations(apple_request).for_restore.at("main").root == old_bank &&
          PrepareYurisWritableRoot({apple_game, preview, "yuris"}) == apple_local &&
          Read(apple_local / "save00002.sd") == "same sandbox old Godot save",
          "Apple playback and save exchange find the original bank within the app data directory");
    Put(preview_bank / ".DS_Store", "empty preview metadata");
    Check(YurisLegacySaveRoot(apple_request) == old_bank,
          "an empty preview scaffold cannot hide the original save");
    Put(preview_bank / "newer.sd", "newer preview save");
    Check(YurisLegacySaveRoot(apple_request) == preview_bank,
          "a populated preview bank retains authority over earlier Godot data");
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto library = godot / "Games";
    const auto rebased = library / "Collection/Moon";
    fs::create_directories(rebased);
    const fs::path old_library = "/private/var/mobile/Containers/Data/Application/"
        "12345678-1234-4abc-8def-123456789abc/Documents/Games";
    const auto old_hash = "f88d4776122c8c0e937fe2d41f9b8d9bf9076528f78c520d3a22d64cf604b5a3";
    const auto moved_bank = godot / "yuris" / old_hash;
    Put(moved_bank / "qsave.sd", "old iOS container slot");
    SaveLocationRequest moved{rebased, preview, "yuris", {}, {}, {}, {}, library,
                              old_library / "Other/Moon"};
    Check(ResolveSaveLocations(moved).for_export.at("main").root == rebased / "savedata",
          "a different managed game cannot select another game's stored path");
    moved.prior_game_root = old_library / "Collection/Moon";
    Check(ResolveSaveLocations(moved).for_export.at("main").root == moved_bank &&
          PrepareYurisWritableRoot(moved) == rebased / "savedata" &&
          Read(rebased / "savedata/qsave.sd") == "old iOS container slot",
          "a rebased iOS card can still use its original YU-RIS bank");
#endif
#endif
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

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
void ExerciseManagedKaGuYa() {
    const Fixture fixture;
    const auto library = fixture.root / "first/Documents/Games";
    const auto user = fixture.root / "first/Library/Application Support";
    const auto moved_library = fixture.root / "second/Documents/Games";
    const auto moved_user = fixture.root / "second/Library/Application Support";
    const auto relative = fs::u8path(u8"Collection/物語");
    const auto slot = fs::path("Save/qsave01.dat");
    const auto game = library / relative;
    const auto moved_game = moved_library / relative;
    fs::create_directories(game);
    SaveLocationRequest request{game, user, "kaguya"};
    const auto legacy = ResolveSaveLocations(request).for_restore.at("main").root;
    Put(legacy / slot, "old bank");
    Put(game / slot, "portable bank");
    request.managed_library = library;
    const auto locations = ResolveSaveLocations(request);
    const auto stable = locations.for_restore.at("main").root;
    Check(stable != legacy && locations.for_export.at("main").root == legacy,
          "export the known KaGuYa bank before its first managed launch");
    Check(PrepareKaGuYaWritableRoot(request) == stable && Read(stable / slot) == "old bank" &&
          Read(legacy / slot) == "old bank" && Read(game / slot) == "portable bank",
          "migrate the known absolute KaGuYa bank without touching either original");
    Put(stable / slot, "new progress");

    fs::create_directories(moved_game.parent_path());
    fs::rename(game, moved_game);
    fs::create_directories(moved_user.parent_path());
    fs::rename(user, moved_user);
    SaveLocationRequest moved{moved_game, moved_user, "kaguya", {}, {}, {}, {}, moved_library};
    const auto rebased = moved_user / stable.lexically_relative(user);
    const auto moved_locations = ResolveSaveLocations(moved);
    Check(moved_locations.for_export.at("main").root == rebased &&
          moved_locations.for_restore.at("main").root == rebased &&
          PrepareKaGuYaWritableRoot(moved) == rebased && Read(rebased / slot) == "new progress",
          "moving the managed library and app data together retains the same KaGuYa bank");

    const auto other_game = moved_library / "Other" / relative.filename();
    Put(other_game / slot, "copy this portable slot");
    SaveLocationRequest other{other_game, moved_user, "kaguya", {}, {}, {}, {}, moved_library};
    const auto other_bank = PrepareKaGuYaWritableRoot(other);
    Check(other_bank != rebased && Read(other_bank / slot) == "copy this portable slot" &&
          Read(other_game / slot) == "copy this portable slot" && Read(rebased / slot) == "new progress",
          "same-name KaGuYa games use distinct banks and leave the portable source intact");
    fs::remove(other_bank / slot);
    Check(PrepareKaGuYaWritableRoot(other) == other_bank && !fs::exists(other_bank / slot),
          "a prior migration does not import a deleted portable slot again");

    other.managed_library = library;
    Check(ResolveSaveLocations(other).for_restore.at("main").root != other_bank,
          "external KaGuYa games retain their absolute-path banks");
}

void ExercisePriorKaGuYaBank() {
    const Fixture fixture;
    const auto library = fixture.root / "moved/Documents/Games";
    const auto user = fixture.root / "moved/Library/Application Support";
    const auto game = library / "Collection/Moon";
    fs::create_directories(game);
    const auto slot = fs::path("Save/qsave01.dat");
    const fs::path old_library = "/private/var/mobile/Containers/Data/Application/"
        "12345678-1234-4abc-8def-123456789abc/Documents/Games";
    const auto old_bank = user / "kaguya/f88d4776122c8c0e937fe2d41f9b8d9bf9076528f78c520d3a22d64cf604b5a3";
    const auto unrelated_bank = user / "kaguya/7c7226d7452060547651d3a12dbf353f7520c84037562409d190848a43bba0a6";
    const auto invalid_bank = user / "kaguya/69a35a18f5bc58f07ffb4a78ecb1d38ee27bf42ca5f765b350ebc2eaec586d07";
    Put(old_bank / slot, "old UUID progress");
    Put(unrelated_bank / slot, "same name in another collection");
    Put(invalid_bank / slot, "invalid stored container");

    SaveLocationRequest request{game, user, "kaguya", {}, {}, {}, {}, library};
    const auto stable = ResolveSaveLocations(request).for_restore.at("main").root;
    request.prior_game_root = old_library / "Other/Moon";
    Check(ResolveSaveLocations(request).for_export.at("main").root == stable,
          "an old path for a different managed directory cannot select its bank");
    request.prior_game_root = old_library.parent_path().parent_path().parent_path() /
        "malformed-uuid/Documents/Games/Collection/Moon";
    Check(ResolveSaveLocations(request).for_export.at("main").root == stable,
          "a malformed app container UUID cannot select a bank");
    request.prior_game_root = old_library / "Collection/../Collection/Moon";
    Check(ResolveSaveLocations(request).for_export.at("main").root == stable,
          "a non-normal old path cannot select a bank");

    request.prior_game_root = old_library / "Collection/Moon";
    const auto before = ResolveSaveLocations(request);
    Check(!fs::exists(stable) && before.for_export.at("main").root == old_bank,
          "a known old UUID and identical managed relative path locate the slot before first launch");
    Check(PrepareKaGuYaWritableRoot(request) == stable && Read(stable / slot) == "old UUID progress" &&
          Read(old_bank / slot) == "old UUID progress" && !fs::exists(game / slot),
          "the first launch after an iOS container move keeps the old absolute bank intact");
}
#endif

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
#if defined(AETHER_TEST_ARTEMIS_SAVES)
            ExerciseArtemis();
#endif
            ExerciseCatSystem2();
            ExerciseYuris();
            ExerciseManagedMajiro();
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
            ExerciseManagedKaGuYa();
            ExercisePriorKaGuYaBank();
#endif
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
