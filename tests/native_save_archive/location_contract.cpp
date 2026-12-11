#include "aether/native_host/bgi_save_bank.h"
#include "aether/native_host/catsystem2_save_bank.h"
#include "aether/native_host/cmvs_save_bank.h"
#include "aether/native_host/ons_save_bank.h"
#include "aether/native_host/renpy_save_bank.h"
#include "aether/native_host/yuris_save_bank.h"
#include "aether/native_host/save_locations.h"
#include "aether/native_host/save_exchange.h"
#include "aether/native_host/launch_router.h"
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
#include "aether/native_host/renpy_launch.h"
#endif

#include <nlohmann/json.hpp>

#if defined(__APPLE__)
#include <CommonCrypto/CommonDigest.h>
#include <sys/stat.h>
#if defined(AETHER_TEST_ADVHD_SAVE_LOCATOR)
#include "advhd/save.h"
#include "../../bridge/native_host/src/advhd_standalone.h"
#endif
#if defined(AETHER_TEST_CMVS_SAVE_LOCATOR)
#include "../../bridge/native_host/src/cmvs_save_storage.h"
#endif
#endif

#if defined(AETHER_TEST_ARTEMIS_SAVES)
#include "aether/native_host/artemis_save_bank.h"
#include "storage/Sha1.h"
#endif

#include <chrono>
#include <future>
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

void ExerciseVisualArtsSaveArchives() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "game";
    const auto user = root / "user";
    const std::pair<std::string, fs::path> banks[] = {
        {"avg32", game / "savedata" / "avg32"},
        {"reallive", game / "savedata_rs"},
        {"uk2", game / "savedata" / "uk2"},
    };
    for (const auto &[runtime, bank] : banks) Put(bank / "001.sav", runtime);
    Put(game / "savedata" / "unrelated.sav", "other bank");
    for (const auto &[runtime, bank] : banks) {
        const SaveLocationRequest request{game, user, runtime, "launcher.exe"};
        const auto locations = ResolveSaveLocations(request);
        Check(locations.for_export.at("main").root == bank &&
              locations.for_restore.at("main").root == bank, "VisualArts uses its Godot bank regardless of launcher");
        const auto archive = root / (runtime + ".zip");
        const auto backup = root / (runtime + "-backup.zip");
        const auto extracted = root / (runtime + "-extracted");
        Check(ExportGameSaveArchive(runtime, request, archive).count == 1 &&
              RestoreSaveArchive(runtime, runtime, {{"main", {extracted}}}, archive, backup).count == 1 &&
              Read(extracted / "001.sav") == runtime, "only the selected VisualArts bank appears inside main/");
        Put(bank / "001.sav", "replacement");
        const auto restored = RestoreGameSaveArchive(runtime, request, archive, backup);
        Check(restored.count == 1 && restored.backed_up &&
              Read(bank / "001.sav") == runtime, "archive restores game progress and backs up the bank");
    }
    Check(Read(game / "savedata" / "unrelated.sav") == "other bank", "other banks remain untouched");
}

void ExerciseLocalizedSiglusSaveLocations() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "game";
    const auto plain = game / "savedata";
    const auto localized = game / "savedata_zh";
    const auto translation = game / "save_chs";
    const SaveLocationRequest request{game, root / "user", "siglus"};
    const auto expect = [&](const fs::path &expected) {
        const auto locations = ResolveSaveLocations(request);
        Check(locations.for_export.at("main").root == expected &&
              locations.for_restore.at("main").root == expected, "localized Siglus uses the runtime save directory");
    };
    fs::create_directory(game);
    expect(plain);
    Put(localized / "0001.sav", "localized");
    Put(plain / "+123.sav", "unrelated");
    Put(plain / "0001.sav" / "child", "directory");
    expect(localized);
    Put(plain / "0027.SAV", "plain");
    expect(plain);
    Put(translation / "0001.sav", "translation");
    expect(translation);
}

void ExerciseRenpyLegacyExport() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "game";
    const auto local = game / "savedata";
    const auto user = root / "user";
    const std::string key(64, '1');
    const auto legacy = user / "renpy_saves" / key;
    const auto decoy = user / "renpy_saves" / std::string(64, '2');
    const auto resolve = [&] { return ResolveRenpyExportBank(game, user, key); };
    Put(local / ".DS_Store", "metadata");
    Put(local / ".aether-save-write-1.tmp", "interrupted write probe");
    Put(decoy / "aether.save", "different game");
    Check(resolve().root == local && !fs::exists(legacy), "RenPy finds only the requested existing key");
    Put(legacy / ".aether-renpy-migrated", "old source marker");
    Check(resolve().root == local, "a legacy RenPy marker without progress cannot populate an archive");
    Put(legacy / "aether.save", "legacy slot");
    Put(legacy / "security_keys.txt", "matching key");
    Put(legacy / "sync/persistent", "signed persistent data");
    Put(legacy / "_engine/compiled/script.rpyc", "script identity");
    Put(legacy / ".aether-save-stage-2/ignore.save", "staged");
    const auto old = resolve();
    const auto archive = root / "legacy.zip";
    const auto snapshot = root / "snapshot";
    Check(old.root == legacy && ExportSaveArchive("RenPy", "renpy", {{"main", {old.root, {}, old.exclude}}}, archive).count == 4 &&
          RestoreSaveArchive("RenPy", "renpy", {{"main", {snapshot}}}, archive, root / "unused.zip").count == 4 &&
          Read(snapshot / "aether.save") == "legacy slot" && Read(snapshot / "security_keys.txt") == "matching key" &&
          Read(snapshot / "sync/persistent") == "signed persistent data" &&
          Read(snapshot / "_engine/compiled/script.rpyc") == "script identity",
          "RenPy exports a complete bank without mixing metadata-only current storage or exporting internals");
    Check(!fs::exists(local / "aether.save") && Read(legacy / "aether.save") == "legacy slot",
          "RenPy export does not migrate or alter any source bank");
    Put(local / ".aether-renpy-migrated", "cleared");
    const auto cleared = resolve();
    Check(cleared.root == local &&
          ExportSaveArchive("RenPy", "renpy", {{"main", {cleared.root, {}, cleared.exclude}}}, root / "empty.zip").error == "no_saves",
          "a local RenPy marker remains authoritative without becoming archived progress");
    fs::rename(legacy, root / "held");
    fs::create_directory_symlink(decoy, legacy);
    Check(resolve().root == local, "RenPy local authority is independent of an unused legacy bank");
    fs::remove(local / ".aether-renpy-migrated");
    Check(resolve().error == "unsafe_path", "never follow a needed redirected RenPy bank");
    fs::remove(legacy);
    fs::remove_all(local);
    fs::create_directory_symlink(decoy, local);
    Check(resolve().error == "unsafe_path", "never follow a redirected local RenPy bank");
    Check(ResolveRenpyExportBank(game, user, "../other").error == "save_location_unavailable",
          "only a canonical digest can identify a RenPy legacy bank");
}

void ExerciseSoftPalArchive() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "game";
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto original = root / "Documents";
#else
    const auto original = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto legacy_slot = original / "SoftPal/00000002/save000.dat";
    const auto local = game / "savedata/softpal";
    const auto incoming = root / "incoming.zip";
    const auto backup = root / "before.zip";
    const SaveLocationRequest request{game, preview, "softpal"};
    fs::create_directory(game);
    Put(legacy_slot, "historical slot");
    Put(root / "incoming/save000.dat", "replacement slot");
    Check(static_cast<bool>(ExportSaveArchive("Novel", "softpal", {{"main", {root / "incoming"}}}, incoming)),
          "build a SoftPal restore fixture");
    Check(ExportGameSaveArchive("Novel", request, root / "outgoing.zip").error == "no_saves" &&
          RestoreGameSaveArchive("Novel", request, incoming, backup).error == "launch_required" &&
          !fs::exists(local) && !fs::exists(backup),
          "SoftPal archive exchange waits for the provider to initialize the game-local bank");
    Put(local / "save000.dat", "portable slot");
    const auto restored = RestoreGameSaveArchive("Novel", request, incoming, backup);
    const auto snapshot = root / "snapshot";
    Check(restored && restored.backed_up && Read(local / "save000.dat") == "replacement slot" &&
          RestoreSaveArchive("Novel", "softpal", {{"main", {snapshot}}}, backup, root / "unused.zip") &&
          Read(snapshot / "save000.dat") == "portable slot" && Read(legacy_slot) == "historical slot",
          "SoftPal restore backs up the active portable bank and preserves the historical bank");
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

void ExerciseArtemisAutomaticSaveSync() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "Story";
    const auto entry = game.generic_u8string();
    const auto query = [&] {
        return ResolveAutomaticSaveSyncRoute(entry, "artemis", entry, "artemis", ArtemisAutomaticSaveDirectory);
    };

    PutArtemisPf8(game / "data.pfs", "[WINDOWS]\nSAVEPATH=./SaveData/\n");
    Put(game / "data.xp3", "explicit KiriKiri entry");
    auto route = query();
    Check(route.bank == "artemis-saves" && route.game == "Story" &&
          fs::u8path(route.path) == game / "SaveData" && !fs::exists(game / "SaveData"),
          "automatic Artemis sync reads the packed configuration without creating or changing saves");
    const auto selected = ResolveAutomaticSaveSyncRoute(entry, "kirikiri",
        (game / "data.xp3").generic_u8string(), "auto", ArtemisAutomaticSaveDirectory);
    Check(selected.bank == "savedata" && fs::u8path(selected.path) == game / "savedata",
          "an explicit XP3 remains in the legacy cloud bank");

    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=savedata\n");
    route = query();
    Check(route.bank == "savedata" && fs::u8path(route.path) == game / "savedata",
          "an exact lowercase Artemis savedata configuration retains the original cloud identity");
    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=Save\n");
    route = query();
    Check(route.bank == "artemis-saves" && fs::u8path(route.path) == game / "Save",
          "Save and SaveData use one Artemis cloud bank with their configured local spelling");
    fs::create_directory(root / "elsewhere");
    fs::create_directory_symlink(root / "elsewhere", game / "Save");
    Check(query().path.empty(), "do not mirror a redirected Artemis save directory");
    fs::remove(game / "Save");
    for (const char *path : {"", ".", "../Other", "scenario", "Progress/Episode"}) {
        Put(game / "system.ini", std::string("[WINDOWS]\nSAVEPATH=") + path + "\n");
        Check(query().path.empty(), "a root-level, unsafe or custom Artemis path does not expose game assets to sync");
    }
    Check(ResolveAutomaticSaveSyncRoute(entry, "artemis", entry, "artemis").path.empty(),
          "a build without an Artemis reader cannot sync to an assumed directory");
}

#if defined(__APPLE__)
void ExerciseAppleArtemisSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto library = godot / "Games";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto library = root / "Games";
#endif
    const auto game = library / "Series" / fs::u8path(u8"Artemis 月");
    const auto bank = [](const fs::path &base, const fs::path &identity, const char *folder) {
        const auto bytes = identity.generic_u8string();
        unsigned char digest[CC_SHA1_DIGEST_LENGTH];
        CC_SHA1(bytes.data(), static_cast<CC_LONG>(bytes.size()), digest);
        std::ostringstream key;
        for (size_t i = 0; i < 10; ++i) key << std::setfill('0') << std::setw(2) << std::hex << unsigned(digest[i]);
        return base / ".artemis-games" / key.str() / folder;
    };
    SaveLocationRequest request{game, preview, "artemis"};
    request.managed_library = library;
    const auto original = bank(godot, game, "Save");
    const auto current = bank(preview, game, "Save");
    const auto local = game / "Save";
    const auto selected = [&] { return ResolveSaveLocations(request).for_export.at("main").root; };

    Put(game / "system/first.iet", "[stop]");
    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=./Save/\n");
    Put(bank(godot, game.parent_path() / "Other", "Save") / "slot.dat", "other title");
    Put(godot / "Save/slot.dat", "unkeyed");
    fs::create_directories(original.parent_path());
    fs::create_directory_symlink(godot / "Save", original);
    Check(ExportGameSaveArchive("Story", request, root / "linked.zip").error == "no_saves",
          "Artemis ignores linked original banks, unkeyed slots and other titles' digests");
    fs::remove(original);
    Put(local / ".DS_Store", "metadata");
    Put(current / ".DS_Store", "metadata");
    fs::create_symlink(godot / "Save/slot.dat", current / "other.dat");
    Put(original / "slot.dat", "original slot");
    fs::permissions(original / "slot.dat", fs::perms::owner_read);
    Put(original / "nested/global.dat", "original globals");
    Check(selected() == original && ResolveSaveLocations(request).for_restore.at("main").root == local,
          "an Apple Artemis game with only metadata or linked Preview files can recover its exact Godot bank");

    const auto check_original = [&](const fs::path &archive, const fs::path &copy) {
        const auto restored = RestoreSaveArchive("Story", "artemis", {{"main", {copy}}}, archive, root / "unused.zip");
        Check(restored && restored.count == 2 && Read(copy / "slot.dat") == "original slot" &&
              Read(copy / "nested/global.dat") == "original globals", "Artemis preserves the original save tree in its ZIP");
    };
    fs::create_symlink(godot / "Save/slot.dat", original / "nested/redirected.dat");
    Check(ExportGameSaveArchive("Story", request, root / "unsafe.zip").error == "unsafe_path",
          "Artemis archive export refuses a linked descendant in an otherwise populated historical bank");
    fs::remove(original / "nested/redirected.dat");
    const auto zip = root / "original.zip";
    const auto exported = ExportGameSaveArchive("Story", request, zip);
    Check(exported && exported.count == 2 && !fs::exists(local / "slot.dat"), "prelaunch Artemis export leaves progress in place");
    check_original(zip, root / "snapshot");
    fs::remove(current / "other.dat");
    Put(current / "slot.dat", "Preview slot");
    Check(selected() == current, "populated Artemis Preview precedes the original Godot bank");
    Put(local / "slot.dat", "local slot");
    Check(selected() == local, "populated Artemis game-local saves precede current Preview");
    fs::remove(current / "slot.dat");
    fs::remove(local / "slot.dat");
    fs::remove(local / ".DS_Store");
    const auto incoming = root / "incoming.zip";
    Put(root / "incoming/slot.dat", "incoming slot");
    Check(static_cast<bool>(ExportSaveArchive("Story", "artemis", {{"main", {root / "incoming"}}}, incoming)),
          "prepare an independent Artemis replacement slot");
    const auto backup = root / "backup.zip";
    const auto restored = RestoreGameSaveArchive("Story", request, incoming, backup);
    Check(restored && restored.backed_up && Read(local / "slot.dat") == "incoming slot" &&
          Read(original / "slot.dat") == "original slot" && Read(original / "nested/global.dat") == "original globals" &&
          (fs::status(original / "slot.dat").permissions() & fs::perms::owner_write) == fs::perms::none,
          "Artemis prelaunch restore writes to the game and preserves the read-only original");
    check_original(backup, root / "before");

    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=progress/story\n");
    Put(godot / "progress/story/slot.dat", "unattributed");
    Put(bank(godot, game, "progress/story") / "slot.dat", "wrong scope");
    Check(ExportGameSaveArchive("Story", request, root / "custom.zip").error == "no_saves",
          "custom Artemis paths cannot import another game's unscoped original saves");
    Put(preview / "progress/story/slot.dat", "custom Preview");
    Check(selected() == preview / "progress/story", "custom Preview Artemis saves retain their existing location");
    const auto savedata = bank(godot, game, "savedata");
    Put(savedata / "slot.dat", "savedata slot");
    Put(game / "system.ini", "[WINDOWS]\nBOOT=system/first.iet\n");
    Check(ExportGameSaveArchive("Story", request, root / "implicit.zip").error == "no_saves",
          "an omitted Artemis save path keeps its existing game-root exchange policy");
    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=savedata\n");
    Check(selected() == savedata, "the original keyed lowercase savedata folder is also recoverable");
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    fs::remove_all(savedata);
    const fs::path containers = "/var/mobile/Containers/Data/Application";
    const auto suffix = game.lexically_relative(library);
    const auto old = containers / "12345678-1234-4abc-8def-123456789abc/Documents/Games" / suffix;
    const auto canonical = fs::u8path("/private" + old.generic_u8string());
    const auto prior = bank(godot, canonical, "savedata");
    const auto alias = bank(godot, old, "savedata");
    Put(prior / "slot.dat", "prior canonical");
    Put(alias / "slot.dat", "prior lexical");
    for (const auto &bad : {old.parent_path() / "Sibling", containers / "invalid/Documents/Games" / suffix}) {
        Put(bank(godot, bad, "savedata") / "slot.dat", "invalid prior");
        request.prior_game_root = bad;
        Check(ExportGameSaveArchive("Story", request, root / "wrong-prior.zip").error == "no_saves",
              "a different Artemis title or malformed previous container UUID cannot supply a save key");
    }
    request.prior_game_root = old;
    Check(selected() == prior, "Artemis prefers the prior canonical iOS game digest over its lexical alias");
    fs::remove_all(prior);
    request.prior_game_root = canonical;
    Check(selected() == alias, "a validated Artemis card can use its lexical digest under current Documents");
    Put(savedata / "slot.dat", "current original");
    Check(selected() == savedata, "current original Artemis saves precede the old-container bank");
    const auto prior_preview = bank(preview, old, "savedata");
    Put(prior_preview / "slot.dat", "previous Preview");
    Check(selected() == prior_preview, "populated prior Artemis Preview precedes current original Godot");
    const auto current_preview = bank(preview, game, "savedata");
    Put(current_preview / "slot.dat", "current Preview");
    Check(selected() == current_preview, "current Artemis Preview takes precedence over previous Preview");
#endif
}
#endif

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

    const auto conventional = game / "Save";
    fs::create_directories(conventional);
    auto scoped = ResolveSaveLocations(request);
    Check(scoped.for_export.at("main").root == per_game && scoped.for_restore.at("main").root == conventional,
          "an empty local directory does not mask the scoped legacy bank or change the restore target");
    Put(conventional / ".DS_Store", "metadata");
    Put(conventional / "cache/preview", "cache");
    Check(ResolveSaveLocations(request).for_export.at("main").root == per_game,
          "local metadata and cache do not supersede scoped legacy progress");
    Put(conventional / "gamestate", "current per-game bank");
    Check(ResolveSaveLocations(request).for_export.at("main").root == conventional &&
          Read(per_game / "gamestate") == "previous per-game bank",
          "populated local progress takes precedence without changing the scoped legacy bank");

    Put(game / "system.ini", "[WINDOWS]\nSAVEPATH=.\n");
    Check(ResolveSaveLocations(request).for_export.at("main").root == game / "savedata",
          "preserve old exchange behavior for saves written into the game root");
    fs::create_directory_symlink(root, game / "redirected");
    for (const auto *path : {"redirected/slots", "../outside", "/external", "C:\\external"}) {
        Put(game / "system.ini", std::string("[WINDOWS]\nSAVEPATH=") + path + '\n');
        const auto invalid = ResolveSaveLocations(request);
        Check(invalid.export_error == "unsafe_path" && invalid.restore_error == "unsafe_path" &&
              invalid.for_export.empty() && invalid.for_restore.empty(),
              "reject Artemis save paths that escape or redirect the authorized game folder");
    }
}
#endif

void ExerciseOnsExport() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto user = root / "godot";
    fs::path game;
    uint64_t hash = 0;
    for (unsigned attempt = 0; attempt < 4096 && (hash >> 63) == 0; ++attempt) {
        game = root / ("ONS game-" + std::to_string(attempt));
        hash = 1469598103934665603ull;
        for (unsigned char byte : game.generic_u8string()) hash = (hash ^ byte) * 1099511628211ull;
    }
    Check((hash >> 63) != 0, "ONS export fixture has a high-bit app bank key");
    const auto prefix = "onscripter_saves/ONS_game-" + game.filename().u8string().substr(9) + "-";
    std::ostringstream unsigned_suffix;
    unsigned_suffix << std::hex << std::setfill('0') << std::setw(16) << hash;
    std::ostringstream signed_suffix;
    signed_suffix << '-' << std::hex << std::setfill('0') << std::setw(15) << (uint64_t{0} - hash);
    const auto current = user / (prefix + unsigned_suffix.str());
    const auto historical = user / (prefix + signed_suffix.str());
    const auto local = game / "savedata";
    Put(local, "block the runtime's local directory");
    Put(current / "save1.dat", "current progress");
    Put(historical / "save1.dat", "wrong older state");
    Put(historical / "save2.dat", "another slot");
    Put(historical / "other.dat", "unrelated file");
    Put(game / "envdata", "loose configuration");
    Put(game / "0.txt", "game script");
    auto selected = ResolveOnsExportBank(game, user);
    Check(selected.error.empty() && selected.root == current &&
          selected.files == decltype(selected.files){{"envdata", game / "envdata"}, {"save2.dat", historical / "save2.dat"}},
          "ONS exports the real unsigned fallback and fills missing recognized files");

    fs::remove(local);
    Put(local / "save1.dat", "local progress");
    Put(current / "save3.dat", "another current slot");
    fs::create_symlink(game / "0.txt", historical / "save4.dat");
    selected = ResolveOnsExportBank(game, user);
    Check(selected.error.empty() && selected.root == local && selected.files.size() == 3 &&
          selected.files.at("save3.dat") == current / "save3.dat" &&
          Read(local / "save1.dat") == "local progress" && Read(current / "save1.dat") == "current progress" &&
          !fs::exists(local / "save2.dat"), "ONS lookup merges without mutating banks or following save links");

    fs::remove_all(local);
    fs::remove_all(current);
    fs::create_directory_symlink(game, current);
    Check(ResolveOnsExportBank(game, user).root == historical, "ONS lookup ignores redirected app banks");
    fs::create_directory_symlink(historical, local);
    Check(ResolveOnsExportBank(game, user).error == "unsafe_path", "ONS lookup rejects redirected local banks");
}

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

    const auto godot_user = root / "godot-user";
    fs::path high_game;
    uint64_t high_hash = 0;
    for (unsigned attempt = 0; attempt < 4096 && (high_hash >> 63) == 0; ++attempt) {
        high_game = root / ("cat-export-" + std::to_string(attempt) + "-story");
        high_hash = 1469598103934665603ull;
        for (unsigned char byte : high_game.u8string()) high_hash = (high_hash ^ byte) * 1099511628211ull;
    }
    Check((high_hash >> 63) != 0, "the export fixture has a high-bit provider key");
    Put(high_game / "savedata", "save directory obstruction");
    const auto app_banks = godot_user / "catsystem2/savedata";
    std::ostringstream unsigned_key;
    unsigned_key << std::hex << std::setw(16) << std::setfill('0') << high_hash;
    std::ostringstream signed_key;
    signed_key << '-' << std::hex << std::setw(15) << std::setfill('0') << (uint64_t{0} - high_hash);
    const auto native_export = app_banks / unsigned_key.str();
    const auto legacy_export = app_banks / signed_key.str();
    Put(native_export / "slot0.aecs2", "new story progress");
    Check(ResolveCatSystem2ExportBank(high_game, godot_user) == native_export,
          "Godot export finds the high-bit provider fallback");
    Put(legacy_export / "slot0.aecs2", "older story progress");
    Check(ResolveCatSystem2ExportBank(high_game, godot_user) == native_export,
          "Godot export prioritizes the provider's current bank over the signed key");
    fs::remove_all(native_export);
    Check(ResolveCatSystem2ExportBank(high_game, godot_user) == legacy_export,
          "Godot export can still read the old signed key");
    fs::remove(high_game / "savedata");
    Put(high_game / "savedata" / "slot0.aecs2", "portable story progress");
    Check(ResolveCatSystem2ExportBank(high_game, godot_user) == high_game / "savedata",
          "Godot export prioritizes the portable bank");
    fs::remove_all(high_game / "savedata");
    fs::create_directory_symlink(legacy_export, high_game / "savedata");
    Check(ResolveCatSystem2ExportBank(high_game, godot_user).empty(),
          "Godot export rejects a redirected local save directory");
}

void ExerciseYurisExport() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "Story";
    const auto user = root / "Godot";
    const auto local = game / "savedata";
    const std::string key(64, 'b');
    const auto legacy = user / "yuris" / key;
    const auto other = user / "yuris" / std::string(64, 'c');
    Put(local / ".DS_Store", "local metadata");
    Put(local / "cache/renderer", "local cache");
    Put(other / "observatory.sd", "other title");
    Check(ResolveYurisExportBank(game, user, key).root == local && !fs::exists(legacy),
          "unrelated YU-RIS banks are not searched");
    Put(legacy / "observatory.sd", "old checkpoint");
    Put(legacy / "observatory.sd.yuris", "old sidecar");
    Check(ResolveYurisExportBank(game, user, key).root == legacy &&
          !fs::exists(local / "observatory.sd") && Read(legacy / "observatory.sd.yuris") == "old sidecar",
          "YU-RIS export selects the authorized old bank when local has only metadata");
    Put(local / kYurisMigrationMarker, "1\n");
    Check(ResolveYurisExportBank(game, user, key).root == local,
          "the local marker preserves a cleared YU-RIS bank");
    fs::remove(local / kYurisMigrationMarker);
    Put(local / "observatory.sd", "new checkpoint");
    fs::remove_all(legacy);
    fs::create_directory_symlink(other, legacy);
    Check(ResolveYurisExportBank(game, user, key).root == local,
          "an unused redirected old bank does not affect current YU-RIS saves");
    fs::remove(local / "observatory.sd");
    Check(ResolveYurisExportBank(game, user, key).error == "unsafe_path",
          "YU-RIS export rejects a redirected old bank when it needs a fallback");
    fs::remove_all(local);
    fs::create_directory_symlink(other, local);
    Check(ResolveYurisExportBank(game, user, key).error == "unsafe_path",
          "YU-RIS export rejects a redirected local bank");
}

#if defined(__APPLE__)
void ExerciseAppleYurisScaffolding() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto game = root / "Story";
    const auto local = game / "savedata";
    const SaveLocationRequest request{game, preview, "yuris"};
    Put(local / ".DS_Store", "local metadata");
    Put(local / "cache/retained", "local cache");
    const auto preview_bank = YurisLegacySaveRoot(request);
    const auto legacy = godot / preview_bank.lexically_relative(preview);
    Put(legacy / "observatory.sd", "legacy unmentioned checkpoint");
    Put(legacy / "observatory.sd.yuris", "legacy unmentioned companion");
    Put(legacy / "replacement.sd", "pre-restore checkpoint");
    Put(legacy / "cache/discarded", "old cache");

    const auto archive = root / "pre-launch.zip";
    const auto exported = ExportGameSaveArchive("Story", request, archive);
    Check(exported && exported.count == 3 && !fs::exists(local / "observatory.sd"),
          "a markerless YU-RIS scaffold exports all authorized Godot slots before launch");
    fs::create_symlink(legacy / "observatory.sd", legacy / "linked.sd");

    const auto broken = root / "broken.zip";
    const auto backup = root / "backed-up.zip";
    Put(broken, "not a save archive");
    Check(!RestoreGameSaveArchive("Story", request, broken, backup) &&
          !fs::exists(local / "observatory.sd") && !fs::exists(backup),
          "an invalid YU-RIS archive cannot start migration");

    const auto incoming = root / "incoming.zip";
    const auto update = root / "update";
    Put(update / "replacement.sd", "restored checkpoint");
    Check(static_cast<bool>(ExportSaveArchive("Story", "yuris", {{"main", {update}}}, incoming)),
          "write a partial YU-RIS archive");
    const auto restored = RestoreGameSaveArchive("Story", request, incoming, backup);
    Check(restored && restored.backed_up && Read(local / "replacement.sd") == "restored checkpoint" &&
          Read(local / "observatory.sd") == "legacy unmentioned checkpoint" &&
          Read(local / "observatory.sd.yuris") == "legacy unmentioned companion" &&
          Read(local / ".DS_Store") == "local metadata" && Read(local / "cache/retained") == "local cache" &&
          !fs::exists(local / "cache/discarded") && !fs::exists(local / "linked.sd") &&
          fs::is_regular_file(local / ".aether-yuris-migrated"),
          "partial YU-RIS restore snapshots the old bank and updates only named slots");
    Check(Read(legacy / "replacement.sd") == "pre-restore checkpoint" &&
          Read(legacy / "observatory.sd") == "legacy unmentioned checkpoint" &&
          Read(legacy / "observatory.sd.yuris") == "legacy unmentioned companion", "old YU-RIS bank stays untouched");
    const auto inspect = root / "backup-check";
    Check(RestoreSaveArchive("Story", "yuris", {{"main", {inspect}}}, backup, root / "unused.zip") &&
          Read(inspect / "replacement.sd") == "pre-restore checkpoint" &&
          Read(inspect / "observatory.sd.yuris") == "legacy unmentioned companion",
          "pre-restore YU-RIS backup contains the original selected slots");

    const auto after = ExportGameSaveArchive("Story", request, root / "after.zip");
    Check(PrepareYurisWritableRoot(request) == local && after && after.count == 3,
          "the initialized local YU-RIS bank stays authoritative and exports only saves");
    for (const auto &name : {"replacement.sd", "observatory.sd", "observatory.sd.yuris"}) fs::remove(local / name);
    Check(ExportGameSaveArchive("Story", request, root / "cleared.zip").error == "no_saves" &&
          PrepareYurisWritableRoot(request) == local && !fs::exists(local / "observatory.sd"),
          "a cleared YU-RIS bank exports no marker and never revives the old slots");

    const auto unrelated = root / "Unrelated";
    const auto other_game = root / "Another Story";
    const SaveLocationRequest redirected{other_game, preview, "yuris"};
    const auto other_preview_bank = YurisLegacySaveRoot(redirected);
    Put(unrelated / "slot.sd", "another game's save");
    Put(other_game / "savedata/.DS_Store", "local metadata");
    fs::create_directories(other_preview_bank.parent_path());
    fs::create_directory_symlink(unrelated, other_preview_bank);
    Check(ExportGameSaveArchive("Another Story", redirected, root / "redirected.zip").error == "no_saves" &&
          ResolveSaveLocations(redirected).migration_sources.empty(),
          "a linked legacy YU-RIS bank cannot supply slots to an otherwise empty game");
}
#endif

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
          ResolveSaveLocations(apple_request).for_restore.at("main").root == apple_local &&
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
    Put(rebased / "savedata/.DS_Store", "older local scaffold");
    SaveLocationRequest moved{rebased, preview, "yuris", {}, {}, {}, {}, library,
                              old_library / "Other/Moon"};
    Check(ResolveSaveLocations(moved).for_export.at("main").root == rebased / "savedata",
          "a different managed game cannot select another game's stored path");
    moved.prior_game_root = old_library / "Collection/Moon";
    Check(ResolveSaveLocations(moved).for_export.at("main").root == moved_bank &&
          ResolveSaveLocations(moved).for_restore.at("main").root == rebased / "savedata" &&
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
    Put(old_game / "savedata/slot.sav", "game-carried progress");
    old_request.managed_library = old_library;
    const auto before = ResolveSaveLocations(old_request);
    const auto stable = before.for_restore.at("main").root;
    Check(stable != legacy && before.for_export.at("main").root == legacy,
          "managed Majiro restores locally and exports an existing absolute-path save");
    const auto old_archive = fixture.root / "old.zip";
    Check(static_cast<bool>(ExportGameSaveArchive("Majiro", old_request, old_archive)),
          "archive the pre-existing Majiro bank before launching");

    Check(PrepareMajiroWritableRoot(old_game, user, old_library) == stable.parent_path() &&
          Read(stable / "slot.sav") == "old progress" && Read(legacy / "slot.sav") == "old progress" &&
          Read(old_game / "savedata/slot.sav") == "game-carried progress",
          "the absolute-path Majiro bank takes priority and preserves game-carried slots");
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

void ExercisePortableMajiro() {
    const Fixture fixture;
    const auto library = fixture.root / "Games";
    const auto game = library / "Novel";
    const auto portable = game / "savedata";
    const auto slot = "majiro_0203.SaV";
    const auto system = "majiro_system.MSS";
    const auto cache = fs::u8path(u8"fc_ＭＳ ゴシック_052x104.FcD");
    SaveLocationRequest request{game, fixture.root / "preview", "majiro"};
    request.managed_library = library;
    Put(portable / "readme.txt", "game data");
    Put(portable / "nested/majiro_0204.sav", "nested slot");
    Put(fixture.root / "outside.sav", "other game");
    fs::create_symlink(fixture.root / "outside.sav", portable / "majiro_last.sav");
    const auto stable = ResolveSaveLocations(request).for_restore.at("main").root;
    Check(!ExportGameSaveArchive("Majiro", request, fixture.root / "unrelated.zip") && !fs::exists(stable),
          "Majiro prelaunch export ignores unrelated files, subdirectories and linked slots");

    Put(portable / slot, "first checkpoint");
    Put(portable / system, "system flags");
    Put(portable / cache, "font cache");
    const auto archive = fixture.root / "portable.zip";
    const auto exported = ExportGameSaveArchive("Majiro", request, archive);
    Check(exported && exported.count == 3 && !fs::exists(stable),
          "prelaunch Majiro export finds only the three regular portable save types");
    Check(PrepareMajiroWritableRoot(game, request.user_root, library) == stable.parent_path() &&
          Read(stable / slot) == "first checkpoint" && Read(stable / system) == "system flags" &&
          Read(stable / cache) == "font cache" && !fs::exists(stable / "nested") &&
          !fs::exists(stable / "readme.txt") && !fs::exists(stable / "majiro_last.sav"),
          "first managed Majiro playback seeds only flat regular saves regardless of extension case");
    fs::remove(stable / slot);
    fs::remove(stable / system);
    fs::remove(stable / cache);
    Check(PrepareMajiroWritableRoot(game, request.user_root, library) == stable.parent_path() &&
          !fs::exists(stable / slot) && !ExportGameSaveArchive("Majiro", request, fixture.root / "cleared.zip") &&
          Read(portable / slot) == "first checkpoint" && Read(portable / system) == "system flags" &&
          Read(portable / cache) == "font cache",
          "clearing a migrated Majiro bank preserves the originals without importing them again");

    // Restore before first playback in a second installation of the host.
    request.user_root = fixture.root / "fresh-preview";
    const auto destination = ResolveSaveLocations(request).for_restore.at("main").root;
    Put(portable / slot, "later checkpoint");
    const auto backup = fixture.root / "previous.zip";
    const auto restored = RestoreGameSaveArchive("Majiro", request, archive, backup);
    Check(restored && restored.backed_up && Read(destination / slot) == "first checkpoint" &&
          Read(destination / system) == "system flags" && Read(destination / cache) == "font cache" &&
          Read(portable / slot) == "later checkpoint" && fs::is_symlink(portable / "majiro_last.sav"),
          "prelaunch Majiro restore uses the managed bank and preserves portable progress");
    const auto snapshot = fixture.root / "previous";
    const auto previous = RestoreSaveArchive("Majiro", "majiro", {{"main", {snapshot}}}, backup,
                                             fixture.root / "unused.zip");
    Check(previous && previous.count == 3 && Read(snapshot / slot) == "later checkpoint" &&
          Read(snapshot / system) == "system flags" && Read(snapshot / cache) == "font cache",
          "the pre-restore backup contains the original portable Majiro bank");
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

std::string BgiTestKey(const fs::path &game, bool godot_signed = false) {
    uint64_t hash = 14695981039346656037ULL;
    for (const unsigned char byte : game.generic_u8string()) hash = (hash ^ byte) * 1099511628211ULL;
    const bool negative = godot_signed && (hash >> 63);
    std::ostringstream key;
    key << (negative ? "-" : "") << std::hex << (negative ? 0 - hash : hash);
    return key.str();
}

std::string CmvsTestKey(const fs::path &path) {
    const auto hex = BgiTestKey(path);
    return std::string(16 - hex.size(), '0') + hex;
}

void ExerciseCmvsLegacyZip(const SaveLocationRequest &request, const fs::path &root, const fs::path &current) {
    // Aether Saves v1 archives made before CMVS host files were filtered.
    // They use ordinary ZIP members and complete SHA-256 manifests.
    constexpr std::string_view mixed =
        "UEsDBBQAAAAAAAAAIQBoMnBWEAAAABAAAAAWAAAAbWFpbi8uY212cy1zeXN0ZW0ubG9ja29sZCBsb2NrIHBheWxvYWRQSwMEFAAA"
        "AAAAAAAhALtTINEKAAAACgAAABoAAABtYWluLy5jbXZzLWxlZ2FjeS1pbXBvcnRlZG9sZCBtYXJrZXJQSwMEFAAAAAAAAAAhANv0"
        "1nIaAAAAGgAAACAAAABtYWluLy5jbXZzLWltcG9ydC1oaXN0b3JpY2FsLnRtcGFyY2hpdmUtc3VwcGxpZWQgaG9zdCBwYXRoUEsD"
        "BBQAAAAAAAAAIQA6hgMsDQAAAA0AAAAZAAAAbWFpbi8uY212cy1pbXBvcnQtNy0wLnRtcHN0YWdlZCBpbXBvcnRQSwMEFAAAAAAA"
        "AAAhAKxZAHgNAAAADQAAABkAAABtYWluLy5jbXZzLXN5c3RlbS03LTAudG1wc3RhZ2VkIHN5c3RlbVBLAwQUAAAAAAAAACEAL780"
        "ChIAAAASAAAADwAAAG1haW4vc3lzdGVtLmRhdG9sZCBhcmNoaXZlIHN5c3RlbVBLAwQUAAAAAAAAACEArl1jIhUAAAAVAAAAEAAA"
        "AG1haW4vc2F2ZTAwMC5iYWtsZWdhY3kgcm91dGluZSBiYWNrdXBQSwMEFAAAAAAAAAAhAJdm13QVAAAAFQAAAA4AAABtYWluL25v"
        "dGVzLmluaWxlZ2FjeSBhbmNpbGxhcnkgZGF0YVBLAwQUAAAACAAAACEAqe5NChMCAAARBAAAEAAAAGFldGhlci1zYXZlLmpzb259"
        "k0trXDEMhf/LXWemkvzOtuuuCt2UUiRLTi6dR5h7CaQh/70aUpIpSboxfsh8x0fHj9M4nva8TtcT23prp83C97ZMV9O9nZb5eJiu"
        "8Wq64b39PPjgZZ+/fPvqx3a4mQ/ndd/fn8vHvPNr198fpzteb31/z/Ph0/Z8ulkeltX2292x//LKZf7t9zD77JYpZa/VkhuwgAEq"
        "EUUwU4m1pG4yikod1EePhSxmgEYxSmtSJUG0EjRMT1fvcXd2w/1hM+/vjqfV9JUNF+wOaVABDiqJgo/YNAVS7VqFy8AByYbiKIgp"
        "Rc0jnNWwslBORh+wn6Gb23lZj6e582677u9eFNDl67FWiTSgBLGOUShooZRSljIiD+ZeSgouUbTl3iGbb0MvkGMvyvH/CsoG/kFj"
        "uECPjO6wxZYLUSXS2nBgjV0TQXYnlLpT9GwOUisYRxRukgU7lQ/Rzw3/P1pzolIyQ0XWZsP7mSQPpSilWOjVEtQmSA6O4I83qnFI"
        "zNJAvewN+m/K1MP8AqwXQNLApXSO4r3tkSMBlkDdbARiN11cEmgPWFtXRQihSrWMkEczkbdA/ykAsBV+jTXhZbRyTolDNootZQi9"
        "NYIu3L1vOath6DqsYWcs6EqqiZoV0jjSCMZviIfjast2Pszv87DEHIYEoJpacB9TSbH6tyGPsCdZLYk1FhEMAqmBpKZImJp54yNM"
        "Tz+e/gBQSwECFAMUAAAAAAAAACEAaDJwVhAAAAAQAAAAFgAAAAAAAAAAAAAAgAEAAAAAbWFpbi8uY212cy1zeXN0ZW0ubG9ja1BL"
        "AQIUAxQAAAAAAAAAIQC7UyDRCgAAAAoAAAAaAAAAAAAAAAAAAACAAUQAAABtYWluLy5jbXZzLWxlZ2FjeS1pbXBvcnRlZFBLAQIU"
        "AxQAAAAAAAAAIQDb9NZyGgAAABoAAAAgAAAAAAAAAAAAAACAAYYAAABtYWluLy5jbXZzLWltcG9ydC1oaXN0b3JpY2FsLnRtcFBL"
        "AQIUAxQAAAAAAAAAIQA6hgMsDQAAAA0AAAAZAAAAAAAAAAAAAACAAd4AAABtYWluLy5jbXZzLWltcG9ydC03LTAudG1wUEsBAhQD"
        "FAAAAAAAAAAhAKxZAHgNAAAADQAAABkAAAAAAAAAAAAAAIABIgEAAG1haW4vLmNtdnMtc3lzdGVtLTctMC50bXBQSwECFAMUAAAA"
        "AAAAACEAL780ChIAAAASAAAADwAAAAAAAAAAAAAAgAFmAQAAbWFpbi9zeXN0ZW0uZGF0UEsBAhQDFAAAAAAAAAAhAK5dYyIVAAAA"
        "FQAAABAAAAAAAAAAAAAAAIABpQEAAG1haW4vc2F2ZTAwMC5iYWtQSwECFAMUAAAAAAAAACEAl2bXdBUAAAAVAAAADgAAAAAAAAAA"
        "AAAAgAHoAQAAbWFpbi9ub3Rlcy5pbmlQSwECFAMUAAAACAAAACEAqe5NChMCAAARBAAAEAAAAAAAAAAAAAAAgAEpAgAAYWV0aGVy"
        "LXNhdmUuanNvblBLBQYAAAAACQAJAF0CAABqBAAAAAA=";
    constexpr std::string_view host_only =
        "UEsDBBQAAAAAAAAAIQBoMnBWEAAAABAAAAAWAAAAbWFpbi8uY212cy1zeXN0ZW0ubG9ja29sZCBsb2NrIHBheWxvYWRQSwMEFAAA"
        "AAgAAAAhAIseBMqkAAAAygAAABAAAABhZXRoZXItc2F2ZS5qc29uFYvLDoIwEEX/ZdaIpRQKbF27MnFjjOljCo20GEpIlPDvDpub"
        "+zh3AzfNQS3QgcJlwPmU1IoJMlhxTn6K0BUZ9CrgK5IQdrnebzRj7H08sgnrgTs/0q17bPBRy0B9UD6e82M9pW9aMOTjZN5EJv+j"
        "X1GTGxSvamKtrFumNENWWM65YIhWi0ZWBrWTVjeOG2eE5ChqxlouhG5b3eiKCZSlLWF/7n9QSwECFAMUAAAAAAAAACEAaDJwVhAA"
        "AAAQAAAAFgAAAAAAAAAAAAAAgAEAAAAAbWFpbi8uY212cy1zeXN0ZW0ubG9ja1BLAQIUAxQAAAAIAAAAIQCLHgTKpAAAAMoAAAAQ"
        "AAAAAAAAAAAAAACAAUQAAABhZXRoZXItc2F2ZS5qc29uUEsFBgAAAAACAAIAggAAABYBAAAAAA==";
    const auto decode = [](std::string_view text) {
        constexpr std::string_view symbols = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
        std::string bytes;
        uint32_t value = 0;
        unsigned bits = 0;
        for (const char symbol : text) {
            if (symbol == '=') break;
            const auto digit = symbols.find(symbol);
            Check(digit != std::string_view::npos, "valid CMVS fixture encoding");
            value = (value << 6) | static_cast<uint32_t>(digit);
            bits += 6;
            if (bits >= 8) {
                bits -= 8;
                bytes.push_back(static_cast<char>((value >> bits) & 0xff));
            }
        }
        return bytes;
    };

    const auto obsolete = root / "legacy-host-only.zip";
    const auto backup = root / "legacy-restore-backup.zip";
    Put(obsolete, decode(host_only));
    Check(RestoreGameSaveArchive("CMVS", request, obsolete, backup).error == "no_saves" && !fs::exists(backup),
          "a valid obsolete host-only CMVS archive cannot write or produce a backup");

    auto old = decode(mixed);
    const auto archive = root / "legacy-mixed.zip";
    Put(archive, old);
    const auto corrupt = root / "legacy-corrupt-host-file.zip";
    const auto payload = old.find("archive-supplied host path");
    Check(payload != std::string::npos, "the historical journal was a stored ZIP payload");
    old[payload] ^= 1;
    Put(corrupt, old);
    Check(RestoreGameSaveArchive("CMVS", request, corrupt, backup).error == "invalid_archive" &&
          !fs::exists(backup) && Read(current / "system.dat") == "replacement system",
          "ignored CMVS host payloads are still validated before modifying Preview");

    const auto restored = RestoreGameSaveArchive("CMVS", request, archive, backup);
    Check(restored && restored.backed_up && Read(current / "system.dat") == "old archive system" &&
          Read(current / "save000.bak") == "legacy routine backup" && Read(current / "notes.ini") == "legacy ancillary data" &&
          Read(current / ".cmvs-legacy-imported") == "1\n" && Read(current / ".cmvs-import-historical.tmp") == "host-only path" &&
          fs::file_size(current / ".cmvs-system.lock") == 0 &&
          !fs::exists(current / ".cmvs-import-7-0.tmp") && !fs::exists(current / ".cmvs-system-7-0.tmp"),
          "older CMVS archives preserve portable data without restoring lock, marker, journal or staging files");
}

void ExerciseCmvsPreviewArchive() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    fs::path game;
    for (int index = 0; index < 1024; ++index) {
        game = root / "Games" / std::to_string(index) / fs::u8path(u8"CMVS 中文");
        if (CmvsTestKey(game).front() == '0') break;
    }
    Check(CmvsTestKey(game).front() == '0', "exercise the padded CMVS Preview path");
    fs::create_directories(game);
    const auto alias = root / "Selected";
    fs::create_directory_symlink(game, alias);
    const auto local = game / "savedata";
    const auto support = root / "Library/Application Support";
    const auto user = support / "Aether ONS Preview";
    const auto current = user / "cmvs" / CmvsTestKey(game);
    const auto lexical = user / "cmvs" / CmvsTestKey(alias);
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto historical = root / "Documents/cmvs" / CmvsTestKey(game);
#else
    const auto historical = support / "Godot/app_userdata/AetherKiri/cmvs" / CmvsTestKey(game);
#endif
    Put(lexical / "system.dat", "other lexical bank");
    Put(user / "cmvs" / BgiTestKey(game) / "system.dat", "other unpadded bank");
    Put(historical / "system.dat", "historical Godot data");
    const SaveLocationRequest request{alias, user, "cmvs"};

    struct ReadOnlyDirectory {
        fs::path directory;
        explicit ReadOnlyDirectory(const fs::path &path) : directory(path) {
            fs::permissions(directory, fs::perms::owner_read | fs::perms::owner_exec);
        }
        ~ReadOnlyDirectory() {
            std::error_code error;
            fs::permissions(directory, fs::perms::owner_all, error);
        }
    };
    const auto media_cannot_be_written = [](const fs::path &directory) {
        const auto probe = directory / "permission-probe";
        std::error_code error;
        if (fs::create_directory(probe, error)) {
            fs::remove(probe);
            return false;
        }
        Check(error == std::errc::permission_denied || error == std::errc::read_only_file_system,
              "verify actual write denial rather than a path or fixture error");
        return true;
    };

    const std::string first_save("CSS1\0first\xff", 11);
    const auto donor = root / "donor";
    const auto incoming = root / "incoming.zip";
    const auto backup = root / "backup.zip";
    Put(donor / "system.dat", first_save);
    Check(static_cast<bool>(ExportSaveArchive("CMVS", "cmvs", {{"main", {donor}}}, incoming)),
          "create a CMVS archive for the permission-gated profile");
    const auto other_engine = root / "other-engine.zip";
    Check(static_cast<bool>(ExportSaveArchive("CMVS", "kirikiri", {{"main", {donor}}}, other_engine)),
          "create an otherwise compatible archive for a different engine");
    const auto corrupt = root / "invalid.zip";
    Put(corrupt, "invalid ZIP");
    {
        const ReadOnlyDirectory read_only(game);
        if (!media_cannot_be_written(game)) {
            std::cout << "CMVS read-only archive checks skipped (permission bypass)\n";
            return;
        }
        const auto locations = ResolveSaveLocations(request);
        Check(locations.export_error.empty() && locations.restore_error.empty() &&
              locations.for_export.at("main").root == current && locations.for_restore.at("main").root == current &&
              locations.migration_sources.empty() && !fs::exists(local) && !fs::exists(current),
              "CMVS selects the provider's canonical, padded Preview bank without creating it");
        Check(ExportGameSaveArchive("CMVS", request, root / "absent.zip").error == "no_saves" &&
              !fs::exists(current) && !fs::exists(local), "absent Preview does not expose any old, unpadded or lexical bank");
        const SaveLocationRequest nested{alias, game / "misconfigured-host", "cmvs"};
        Check(ExportGameSaveArchive("CMVS", nested, root / "inside.zip").error == "unsafe_path" &&
              RestoreGameSaveArchive("CMVS", nested, incoming, backup).error == "unsafe_path" &&
              !fs::exists(nested.user_root), "the external Preview bank must stay outside the canonical game");
        Check(RestoreGameSaveArchive("Wrong title", request, incoming, backup).error == "different_game" &&
              RestoreGameSaveArchive("CMVS", request, other_engine, backup).error == "different_game" &&
              RestoreGameSaveArchive("CMVS", request, corrupt, backup).error == "invalid_archive" &&
              !fs::exists(current) && !fs::exists(local) && !fs::exists(backup),
              "invalid title, engine or ZIP cannot create a CMVS bank or backup");
        const auto restored = RestoreGameSaveArchive("CMVS", request, incoming, backup);
        Check(restored && restored.count == 1 && !restored.backed_up && !fs::exists(backup) &&
              Read(current / "system.dat") == first_save && !fs::exists(local),
              "validated CMVS restore creates only the active Preview bank");

        Put(current / "save999.dat", "preserved slot");
        Put(current / ".cmvs-system.lock", "");
        Put(current / ".cmvs-legacy-imported", "1\n");
        Put(current / ".cmvs-import-historical.tmp", "host-only path");
        Put(current / ".cmvs-system-1-0.tmp", "incomplete write");
        const auto cold_zip = root / "cold.zip";
        const auto snapshot = root / "cold-snapshot";
        Check(ExportGameSaveArchive("CMVS", request, cold_zip).count == 2 &&
              RestoreSaveArchive("CMVS", "cmvs", {{"main", {snapshot}}}, cold_zip, root / "unused.zip").count == 2 &&
              Read(snapshot / "system.dat") == first_save && Read(snapshot / "save999.dat") == "preserved slot" &&
              !fs::exists(snapshot / ".cmvs-system.lock") && !fs::exists(snapshot / ".cmvs-import-historical.tmp"),
              "cold CMVS export contains the effective files and leaves out all host storage internals");
        const auto update = root / "update.zip";
        Put(donor / "system.dat", "replacement system");
        Put(donor / "save010.dat", "new slot");
        Check(static_cast<bool>(ExportSaveArchive("CMVS", "cmvs", {{"main", {donor}}}, update)), "create a CMVS update archive");
        Put(backup, "backup already exists");
        Check(!RestoreGameSaveArchive("CMVS", request, update, backup) &&
              Read(current / "system.dat") == first_save && !fs::exists(current / "save010.dat") &&
              Read(backup) == "backup already exists", "CMVS restore preserves Preview if it cannot back up the existing saves");
        fs::remove(backup);
        const auto applied = RestoreGameSaveArchive("CMVS", request, update, backup);
        const auto previous = root / "previous";
        Check(applied && applied.backed_up && applied.count == 2 &&
              Read(current / "system.dat") == "replacement system" && Read(current / "save010.dat") == "new slot" &&
              Read(current / "save999.dat") == "preserved slot" && Read(current / ".cmvs-legacy-imported") == "1\n" &&
              Read(current / ".cmvs-import-historical.tmp") == "host-only path" &&
              RestoreSaveArchive("CMVS", "cmvs", {{"main", {previous}}}, backup, root / "unused.zip").count == 2 &&
              Read(previous / "system.dat") == first_save && Read(previous / "save999.dat") == "preserved slot" &&
              !fs::exists(previous / ".cmvs-legacy-imported") && !fs::exists(previous / ".cmvs-system.lock"),
              "CMVS backs up the old Preview files and preserves unmentioned files and storage markers");

        const auto held_system = root / "held-system.dat";
        fs::rename(current / "system.dat", held_system);
        fs::create_directory(current / "system.dat");
        Put(current / "save010.dat", "before write conflict");
        const auto rollback_backup = root / "rollback.zip";
        const auto rollback = RestoreGameSaveArchive("CMVS", request, update, rollback_backup);
        Check(rollback.error == "write_failed" && rollback.backed_up && fs::exists(rollback_backup) &&
              Read(current / "save010.dat") == "before write conflict" && fs::is_directory(current / "system.dat"),
              "a failed CMVS Preview restore rolls back an earlier file and retains the backup");
        fs::remove(current / "system.dat");
        fs::rename(held_system, current / "system.dat");
        fs::create_symlink(lexical / "system.dat", current / "save008.dat");
        Check(ExportGameSaveArchive("CMVS", request, root / "linked-slot.zip").error == "unsafe_path" &&
              RestoreGameSaveArchive("CMVS", request, update, root / "linked-slot-backup.zip").error == "unsafe_path",
              "a recognized CMVS save symlink cannot be read or backed up");
        fs::remove(current / "save008.dat");
        fs::rename(current, root / "held-preview");
        fs::create_directory_symlink(lexical, current);
        Check(ExportGameSaveArchive("CMVS", request, root / "linked-preview.zip").error == "unsafe_path" &&
              RestoreGameSaveArchive("CMVS", request, update, root / "linked-preview-backup.zip").error == "unsafe_path" &&
              !fs::exists(lexical / "save010.dat"), "redirected Preview cannot expose or overwrite another bank");
        fs::remove(current);
        fs::rename(root / "held-preview", current);
    }

    Put(local / "system.dat", "stale readable local");
    Put(local / ".cmvs-system.lock", "");
    {
        const ReadOnlyDirectory read_only(game);
        Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
              ResolveSaveLocations(request).for_restore.at("main").root == local,
              "a writable existing CMVS bank remains local even when its parent is read-only");
    }
    fs::remove(local / ".cmvs-system.lock");
    fs::create_symlink(lexical / "system.dat", local / ".cmvs-system.lock");
    {
        const ReadOnlyDirectory read_only(local);
        Check(ResolveSaveLocations(request).restore_error == "unsafe_path",
              "a redirected local CMVS lock cannot masquerade as a read-only bank");
    }
    fs::remove(local / ".cmvs-system.lock");
    Put(local / ".cmvs-system.lock", "corrupt lock");
    Check(!ResolveSaveLocations(request).restore_error.empty(), "a malformed local CMVS lock cannot select Preview");
    Put(local / ".cmvs-system.lock", "");
    {
        const ReadOnlyDirectory read_only(local);
        Check(media_cannot_be_written(local) &&
              ResolveSaveLocations(request).for_export.at("main").root == current &&
              ResolveSaveLocations(request).for_restore.at("main").root == current,
              "an existing readable bank and lock cannot conceal genuinely unwritable game-local storage");
        const auto from_preview = root / "preview-still-active.zip";
        Check(ExportGameSaveArchive("CMVS", request, from_preview).count == 3 &&
              Read(local / "system.dat") == "stale readable local", "unwritable local files cannot replace the active Preview");
        ExerciseCmvsLegacyZip(request, root, current);
    }
    const auto local_backup = root / "local-backup.zip";
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          ResolveSaveLocations(request).for_restore.at("main").root == local &&
          RestoreGameSaveArchive("CMVS", request, incoming, local_backup) && Read(local / "system.dat") == first_save &&
          Read(current / "system.dat") == "old archive system" && Read(lexical / "system.dat") == "other lexical bank" &&
          Read(historical / "system.dat") == "historical Godot data",
          "writable game-local storage again takes precedence and Preview and Godot banks stay untouched");
    fs::remove_all(local);
    fs::create_directory_symlink(lexical, local);
    Check(ExportGameSaveArchive("CMVS", request, root / "linked-local.zip").error == "unsafe_path" &&
          RestoreGameSaveArchive("CMVS", request, incoming, root / "linked-local-backup.zip").error == "unsafe_path",
          "a linked local bank fails explicitly instead of redirecting I/O or falling back");
    fs::remove(local);
    Put(local, "regular file replacing the save folder");
    Check(ResolveSaveLocations(request).export_error == "unsafe_path" &&
          ResolveSaveLocations(request).restore_error == "unsafe_path",
          "a non-directory CMVS bank cannot be treated as read-only game media");
}

std::string RfvpTestKey(const fs::path &game, const fs::path &script, const std::string &nls) {
    const auto bytes = game.generic_u8string() + '\0' + script.generic_u8string() + '\0' + nls;
    uint64_t hash = 0xcbf29ce484222325ULL;
    for (const unsigned char byte : bytes) hash = (hash ^ byte) * 0x100000001b3ULL;
    std::ostringstream key;
    key << std::hex << std::setfill('0') << std::setw(16) << hash;
    return key.str();
}

void ExerciseRfvpSelectedHcbArchive() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "Games/RFVP";
    const auto user = root / "files";
    const fs::path script = "Script/input.hcb";
    const fs::path slot = "save/rfvp_s000.bin";
    const auto nested = game / "Script/savedata/rfvp" / RfvpTestKey({}, script.filename(), "UTF8");
    const auto folder = game / "savedata/rfvp" / RfvpTestKey({}, script, "UTF8");
    std::string hcb(23, '\0');
    hcb[0] = 8; // Descriptor offset.
    hcb[8] = 4; // Script entry offset.
    Put(game / script, hcb);
    Put(game / "Other.hcb", "unselected HCB");
    Put(game / "aether_config.json", R"({"text":{"encoding":"UTF-8"}})");
    Put(nested / slot, "nested playback slot");
    Put(folder / slot, "directory startup slot");
    const SaveLocationRequest request{game, user, "rfvp", script.generic_u8string()};

    const auto archive = root / "nested.zip";
    const auto snapshot = root / "snapshot";
    Check(ExportGameSaveArchive("RFVP", request, archive).count == 1 &&
          RestoreSaveArchive("RFVP", "rfvp", {{"main", {snapshot}}}, archive, root / "unused.zip") &&
          Read(snapshot / slot) == "nested playback slot",
          "a library card selecting a nested HCB exports the playback bank with the library encoding");

    Put(nested / slot, "newer playback slot");
    const auto backup = root / "before-restore.zip";
    Check(RestoreGameSaveArchive("RFVP", request, archive, backup) &&
          Read(nested / slot) == "nested playback slot" && Read(folder / slot) == "directory startup slot" &&
          RestoreSaveArchive("RFVP", "rfvp", {{"main", {snapshot}}}, backup, root / "snapshot-backup.zip") &&
          Read(snapshot / slot) == "newer playback slot",
          "restoring the nested playback bank backs up that bank and leaves the directory startup bank alone");

    auto explicit_startup = request;
    explicit_startup.startup_script = script.generic_u8string();
    Check(ResolveSaveLocations(explicit_startup).for_restore.at("main").root == folder,
          "explicit directory startup retains the original root and relative bank key");

    auto selected_exe = request;
    selected_exe.launch_file = "Script/Game.EXE";
    Put(game / selected_exe.launch_file, "executable beside selected HCB");
    Check(ResolveSaveLocations(selected_exe).for_restore.at("main").root == nested,
          "a selected executable uses the single HCB beside it");
    Put(game / "Script/ambiguous.hcb", "second HCB");
    Check(ResolveSaveLocations(selected_exe).restore_error == "save_location_unavailable",
          "an executable with multiple sibling HCBs does not select a save bank");
#if !defined(_WIN32)
    auto aliased = request;
    aliased.game_root = root / "alias";
    fs::create_directory_symlink(game, aliased.game_root);
    Check(ResolveSaveLocations(aliased).for_restore.at("main").root == nested,
          "a library alias resolves to the same canonical playback bank");
    fs::rename(nested, root / "outside-bank");
    fs::create_directory_symlink(root / "outside-bank", nested);
    const auto unsafe = ResolveSaveLocations(aliased);
    Check(unsafe.export_error == "unsafe_path" && unsafe.restore_error == "unsafe_path",
          "a redirected bank under the nested playback root is rejected");
#endif
}

#if defined(__APPLE__)
std::string GodotSha256(const std::string &text) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(text.data(), static_cast<CC_LONG>(text.size()), digest);
    std::ostringstream key;
    for (const auto byte : digest) {
        key << std::hex << std::setw(2) << std::setfill('0') << unsigned(byte);
    }
    return key.str();
}

void ExerciseQlieSaveLocations() {
    const Fixture fixture;
    const auto user = fs::canonical(fixture.root) / "user";
    const auto game = user / "Games/QLIE";
    const auto legacy = user / "qlie_saves" / GodotSha256("user://Games/QLIE") / "SaveData";
    const auto local = game / "SaveData";
    const auto state = local / ".aether-local-bank-v1";
    const auto fallback = legacy.parent_path() / ".aether-save-bank";
    const SaveLocationRequest request{game, user, "qlie"};
    Put(local / "outdated.svd", "previous local slot");
    Put(legacy / "latest.svd", "newer fallback slot");
    const auto sync = ResolveAutomaticSaveSyncRoute(game.u8string(), "qlie", game.u8string(), "qlie");
    Check(sync.path == local.u8string() && sync.game == "QLIE" && sync.bank == "savedata",
          "QLIE synchronizes capitalized SaveData through the legacy cloud bank");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local,
          "QLIE uses an existing local bank when the fallback was inactive");
    Put(fallback, "active");
    Check(ResolveSaveLocations(request).for_export.at("main").root == legacy &&
          ResolveSaveLocations(request).for_restore.at("main").root == local,
          "QLIE export follows the active fallback and restore targets capitalized SaveData");

    const auto incoming = fixture.root / "incoming";
    const auto archive = fixture.root / "incoming.zip";
    const auto backup = fixture.root / "backup.zip";
    Put(incoming / "restored.svd", "portable slot");
    Check(static_cast<bool>(ExportSaveArchive("QLIE", "qlie", {{"main", {incoming}}}, archive)),
          "create a QLIE archive");
    const auto restored = RestoreGameSaveArchive("QLIE", request, archive, backup);
    Check(restored && restored.backed_up && fs::is_regular_file(state) &&
          Read(local / "latest.svd") == "newer fallback slot" &&
          Read(local / "restored.svd") == "portable slot" &&
          Read(legacy / "latest.svd") == "newer fallback slot",
          "QLIE restores over the migrated bank without changing the source");
    bool displaced = false;
    for (const auto &entry : fs::directory_iterator(game)) {
        if (entry.path().filename().u8string().find(".aether-save-backup-") == 0) {
            displaced = Read(entry.path() / "outdated.svd") == "previous local slot";
        }
    }
    Check(displaced, "keep the displaced game-local bank");
    const auto snapshot = fixture.root / "snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("QLIE", "qlie", {{"main", {snapshot}}},
                                             backup, fixture.root / "unused.zip")) &&
          Read(snapshot / "latest.svd") == "newer fallback slot" &&
          !fs::exists(snapshot / "restored.svd") && !fs::exists(snapshot / state.filename()),
          "portable backup holds the pre-restore slots without the local marker");
    fs::remove(local / "latest.svd");
    fs::remove_all(legacy);
    Check(PrepareQlieSaveDirectory(request) == local && !fs::exists(local / "latest.svd"),
          "completed migration survives a missing fallback without resurrecting a deleted slot");
    fs::remove(state);
    Check(ResolveSaveLocations(request).restore_error == "save_location_unavailable" &&
          PrepareQlieSaveDirectory(request).empty(),
          "block launch when an identified active fallback is missing");
    fs::remove(fallback);
    const auto fresh_game = user / "Games/Fresh QLIE";
    fs::create_directories(fresh_game);
    const auto fresh_bank = fresh_game / "SaveData";
    Check(PrepareQlieSaveDirectory({fresh_game, user, "qlie"}) == fresh_bank &&
          fs::is_regular_file(fresh_bank / state.filename()), "prepare an empty local bank for a first launch");
    fs::create_symlink(archive, fresh_bank / "redirect.svd");
    Check(PrepareQlieSaveDirectory({fresh_game, user, "qlie"}).empty(),
          "refuse a redirected slot in the game-local bank");
}

void ExerciseAppleMajiroSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto library = godot / "Games";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto library = support / "Games";
#endif
    const auto game = library / "Collection/Moon";
    SaveLocationRequest request{game, preview, "majiro"};
    request.managed_library = library;
    const auto bank_path = [](const fs::path &base, const std::string &identity) {
        return base / "majiro" / GodotSha256(identity) / "savedata";
    };
    const auto original = bank_path(godot, game.generic_u8string());
    const auto absolute_preview = bank_path(preview, game.generic_u8string());
    const auto stable = bank_path(preview, "managed:Collection/Moon");
    const auto portable = game / "savedata";
    constexpr auto slot = "majiro_0203.sav";
    constexpr auto system = "majiro_system.mss";
    fs::create_directories(game);
    const auto other = bank_path(godot, (library / "Other/Moon").generic_u8string());
    Put(other / slot, "other title");
    fs::create_directories(original.parent_path());
    fs::create_directory_symlink(other, original);
    Check(!ExportGameSaveArchive("Moon", request, root / "linked.zip") && !fs::exists(stable),
          "another game's linked Majiro bank cannot supply an Apple export");
    fs::remove(original);

    Put(original / slot, "original slot");
    Put(original / system, "original flags");
    Put(portable / slot, "packaged default");
    fs::create_directories(stable);
    fs::create_directories(absolute_preview);
    const auto archive = root / "original.zip";
    const auto exported = ExportGameSaveArchive("Moon", request, archive);
    const auto snapshot = root / "export";
    Check(exported && exported.count == 2 && fs::is_empty(stable) &&
          RestoreSaveArchive("Moon", "majiro", {{"main", {snapshot}}}, archive, root / "unused.zip") &&
          Read(snapshot / slot) == "original slot" && Read(snapshot / system) == "original flags",
          "prelaunch Majiro export finds the original Apple bank ahead of game-carried defaults");

    Put(original / slot, "newer original slot");
    Put(original / system, "newer original flags");
    const auto backup = root / "previous.zip";
    const auto restored = RestoreGameSaveArchive("Moon", request, archive, backup);
    const auto previous = root / "previous";
    Check(restored && restored.backed_up &&
          RestoreSaveArchive("Moon", "majiro", {{"main", {previous}}}, backup, root / "unused-backup.zip") &&
          Read(previous / slot) == "newer original slot" && Read(previous / system) == "newer original flags" &&
          Read(stable / slot) == "original slot" && Read(stable / system) == "original flags" &&
          Read(original / slot) == "newer original slot" && Read(original / system) == "newer original flags" &&
          Read(portable / slot) == "packaged default",
          "first Majiro restore backs up both original files and writes only the stable Preview bank");
    Put(absolute_preview / slot, "existing absolute Preview");
    Check(ResolveSaveLocations(request).for_export.at("main").root == stable,
          "the populated stable Majiro bank wins over absolute Preview, original and portable stores");
    fs::remove(stable / slot);
    fs::remove(stable / system);
    Check(fs::is_regular_file(stable / ".aether-local-bank-v1") &&
          !ExportGameSaveArchive("Moon", request, root / "cleared.zip"),
          "cleared stable Majiro slots remain empty while the marker survives");
    fs::remove_all(stable);
    Check(ResolveSaveLocations(request).for_export.at("main").root == absolute_preview &&
          PrepareMajiroWritableRoot(game, preview, library) == stable.parent_path() &&
          Read(stable / slot) == "existing absolute Preview" && !fs::exists(stable / system) &&
          Read(original / slot) == "newer original slot", "an established absolute Majiro Preview bank wins as a whole");
    fs::remove_all(stable);
    fs::remove(absolute_preview / slot);
    Put(absolute_preview / ".aether-local-bank-v1", "previously cleared");
    Check(!ExportGameSaveArchive("Moon", request, root / "cleared-preview.zip"),
          "a marked clear in the old absolute Majiro Preview bank suppresses original and portable slots");
    fs::remove_all(absolute_preview);
    fs::remove(original / slot);
    fs::remove(original / system);
    Put(original / ".aether-local-bank-v1", "old migration marker");
    Put(original / ".DS_Store", "metadata");
    Put(original / "cache/asset", "passive cache");
    Check(ResolveSaveLocations(request).for_export.at("main").root == portable,
          "metadata in the original Apple bank cannot hide portable Majiro progress");
    Put(stable, "blocked");
    Check(ResolveSaveLocations(request).restore_error == "unsafe_path" && Read(stable) == "blocked",
          "a file obstructing Majiro writable storage cannot become a migration destination");
    fs::remove(stable);
    fs::create_directory_symlink(other, stable);
    Check(ResolveSaveLocations(request).restore_error == "unsafe_path" && Read(other / slot) == "other title",
          "a linked Majiro writable bank cannot redirect restoration to another title");
    fs::remove(stable);

    const auto external = root / "External/Moon";
    fs::create_directories(external);
    const auto external_source = bank_path(godot, external.generic_u8string());
    const auto external_target = bank_path(preview, external.generic_u8string());
    Put(external_source / slot, "external checkpoint");
    SaveLocationRequest external_request{external, preview, "majiro"};
    external_request.managed_library = library;
    const auto external_locations = ResolveSaveLocations(external_request);
    Check(external_locations.for_export.at("main").root == external_source &&
          external_locations.for_restore.at("main").root == external_target &&
          PrepareMajiroWritableRoot(external, preview, library) == external_target.parent_path() &&
          Read(external_target / slot) == "external checkpoint" && Read(external_source / slot) == "external checkpoint",
          "an external Apple Majiro game keeps its absolute Preview identity when recovering its original");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    fs::remove_all(stable);
    fs::remove_all(absolute_preview);
    fs::remove_all(original);
    fs::remove_all(portable);
    const fs::path sandbox = "/private/var/mobile/Containers/Data/Application";
    const auto old = sandbox / "12345678-1234-4abc-8def-123456789abc/Documents/Games/Collection/Moon";
    for (const auto &invalid : {old.parent_path() / "Other",
                                sandbox / "invalid-uuid/Documents/Games/Collection/Moon"}) {
        request.prior_game_root = invalid;
        Put(bank_path(godot, invalid.generic_u8string()) / slot, "unrelated checkpoint");
        Check(!ExportGameSaveArchive("Moon", request, root / "invalid.zip"),
              "an invalid UUID or mismatched managed suffix cannot authorize an old Majiro hash");
    }
    request.prior_game_root = old;
    const auto prior_bank = bank_path(godot, old.generic_u8string());
    Put(prior_bank / slot, "old UUID slot");
    Put(original / slot, "current original slot");
    Check(ResolveSaveLocations(request).for_export.at("main").root == original,
          "current absolute Majiro Godot identity takes priority over an old iOS UUID");
    const auto prior_preview = bank_path(preview, old.generic_u8string());
    Put(prior_preview / slot, "past Preview slot");
    fs::create_directories(absolute_preview);
    Check(ResolveSaveLocations(request).for_export.at("main").root == prior_preview,
          "populated prior iOS Majiro Preview wins over original banks and empty current Preview");
    Put(absolute_preview / slot, "current Preview slot");
    Check(ResolveSaveLocations(request).for_export.at("main").root == absolute_preview,
          "current absolute Majiro Preview wins over a validated prior Preview identity");
    fs::remove_all(absolute_preview);
    fs::remove_all(prior_preview);
    fs::remove_all(original);
    const auto selected = ResolveSaveLocations(request);
    Check(selected.for_export.at("main").root == prior_bank && selected.for_restore.at("main").root == stable &&
          RestoreGameSaveArchive("Moon", request, archive, root / "prior.zip") &&
          RestoreSaveArchive("Moon", "majiro", {{"main", {root / "prior-backup"}}}, root / "prior.zip",
                             root / "unused-prior.zip") &&
          Read(root / "prior-backup" / slot) == "old UUID slot" && Read(prior_bank / slot) == "old UUID slot" &&
          Read(stable / slot) == "original slot",
          "a prior iOS Majiro card selects its hash in current Documents and restores to stable storage");
#endif
}

std::string OnsTestBankName(const fs::path &game, bool signed_archive_key = false) {
    uint64_t hash = 1469598103934665603ull;
    for (const unsigned char byte : game.generic_u8string()) hash = (hash ^ byte) * 1099511628211ull;
    std::string leaf = game.filename().u8string();
    for (char &c : leaf) {
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
              c == '-' || c == '_')) c = '_';
    }
    const bool negative = signed_archive_key && (hash >> 63);
    std::ostringstream name;
    name << leaf << '-' << (negative ? "-" : "") << std::hex << std::setfill('0')
         << std::setw(negative ? 15 : 16) << (negative ? 0 - hash : hash);
    return name.str();
}

void ExerciseAppleOnsSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto user = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto library = godot / "Games";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto library = support / "Games";
#endif
    Check(OnsTestBankName("/games/Story") == "Story-e40c05b0cf3b4a2d" &&
          OnsTestBankName("/games/Story", true) == "Story--1bf3fa4f30c4b5d3", "ONS signed and unsigned key vectors");
    fs::path game;
    for (int index = 0; index < 256; ++index) {
        game = library / std::to_string(index) / fs::u8path(u8"ONS 中文");
        if (OnsTestBankName(game) != OnsTestBankName(game, true)) break;
    }
    const auto key = OnsTestBankName(game);
    const auto alias = OnsTestBankName(game, true);
    Check(key != alias, "exercise distinct ONS signed and unsigned directory names");
    const auto preview = user / "onscripter_saves" / key;
    const auto preview_alias = user / "onscripter_saves" / alias;
    const auto original = godot / "onscripter_saves" / key;
    const auto original_alias = godot / "onscripter_saves" / alias;
    const auto local = game / "savedata";
    SaveLocationRequest request{game, user, "onscripter"};
    request.managed_library = library;
    Put(game / "0.txt", "fixture");
    Put(root / "other-bank/save4.dat", "other game");
    fs::create_directories(original.parent_path());
    fs::create_directory_symlink(root / "other-bank", original);
    Check(!ExportGameSaveArchive("Story", request, root / "linked-source.zip"), "ignore a linked original ONS bank");
    fs::remove(original);
    Put(original / "save4.dat", "old checkpoint");
    const auto incoming = root / "old-slot.zip";
    const auto first = ExportGameSaveArchive("Story", request, incoming);
    Check(first && first.count == 1 && !fs::exists(local) && !fs::exists(preview),
          "prelaunch ONS export finds the original Apple provider bank without creating save directories");

    Put(local / "save1.dat", "local slot");
    Put(local / "notes/custom.bin", "existing local attachment");
    Put(local / ".aether-local-bank-v1", "marker from a different migration");
    Put(preview / "save1.dat", "older duplicate");
    Put(preview / "save2.dat", "Preview slot");
    Put(preview_alias / "save2.dat", "old Preview alias duplicate");
    Put(preview_alias / "save3.dat", "Preview alias slot");
    Put(original / "save3.dat", "old Godot duplicate");
    Put(original / "save4.dat", "Godot slot");
    Put(original_alias / "save4.dat", "old Godot alias duplicate");
    Put(original_alias / "save5.dat", "Godot alias slot");
    Put(game / "save5.dat", "packaged duplicate");
    Put(game / "save6.dat", "packaged slot");
    Put(original / "save77.DAT", "wrong extension case");
    Put(original / "saveX.dat", "wrong slot number");
    Put(original / "nested/save10.dat", "not a flat slot");
    Put(root / "outside", "outside bank");
    fs::create_symlink(root / "outside", original / "save11.dat");
    fs::create_symlink(root / "outside", game / "save12.dat");
    std::map<std::string, std::string> expected{
        {"save1.dat", "local slot"}, {"save2.dat", "Preview slot"}, {"save3.dat", "Preview alias slot"},
        {"save4.dat", "Godot slot"}, {"save5.dat", "Godot alias slot"}, {"save6.dat", "packaged slot"},
        {"notes/custom.bin", "existing local attachment"},
    };
    for (const char *name : {"envdata", "gloval.sav", "kidoku.dat", "NScrllog.dat", "NScrflog.dat", "stdout.txt", "stderr.txt"}) {
        Put(original / name, name);
        expected.emplace(name, name);
    }
    const auto check_zip = [&](const fs::path &archive, const fs::path &snapshot) {
        const auto unpacked = RestoreSaveArchive("Story", "onscripter", {{"main", {snapshot}}}, archive, root / "unused.zip");
        Check(unpacked && unpacked.count == expected.size(), "ONS ZIP contains the selected files once each");
        for (const auto &[name, contents] : expected) {
            Check(Read(snapshot / name) == contents, "ONS ZIP used an incorrect source for " + name);
        }
    };
    const auto merged = root / "before-play.zip";
    Check(ExportGameSaveArchive("Story", request, merged) && !fs::exists(local / "save2.dat"),
          "prelaunch ONS export merges missing slots without seeding local storage");
    check_zip(merged, root / "merged");
    const auto backup = root / "previous.zip";
    Check(!RestoreGameSaveArchive("Other", request, incoming, backup) && !fs::exists(backup) &&
          !fs::exists(local / "save2.dat"), "rejected ONS archives leave all banks untouched");
    const auto restored = RestoreGameSaveArchive("Story", request, incoming, backup);
    Check(restored && restored.backed_up && Read(local / "save4.dat") == "old checkpoint" &&
          Read(original / "save4.dat") == "Godot slot" && Read(original_alias / "save4.dat") == "old Godot alias duplicate" &&
          Read(game / "save5.dat") == "packaged duplicate" && Read(root / "outside") == "outside bank" &&
          !fs::exists(local / "save11.dat") && !fs::exists(local / "save12.dat"),
          "ONS restore preserves original sources and installs only regular files");
    check_zip(backup, root / "previous");
    for (const auto &[name, contents] : expected) {
        if (name != "save4.dat") Check(Read(local / name) == contents, "ONS restore lost " + name);
    }

    fs::remove_all(local);
    Put(local, "blocks directory");
    expected["save1.dat"] = "older duplicate";
    expected.erase("notes/custom.bin");
    const auto fallback_backup = root / "fallback.zip";
    const auto fallback = RestoreGameSaveArchive("Story", request, incoming, fallback_backup);
    Check(fallback && fallback.backed_up && Read(local) == "blocks directory" &&
          Read(preview / "save4.dat") == "old checkpoint" && Read(original / "save4.dat") == "Godot slot",
          "a blocked ONS savedata directory restores to the writable unsigned Preview fallback");
    check_zip(fallback_backup, root / "fallback-previous");
    fs::rename(preview, root / "saved-preview");
    fs::create_directory_symlink(root / "other-bank", preview);
    Check(!RestoreGameSaveArchive("Story", request, incoming, root / "linked-preview.zip") &&
          Read(root / "other-bank/save4.dat") == "other game" && Read(local) == "blocks directory",
          "a linked ONS fallback cannot redirect a restore out of the authorized Preview store");
    fs::remove(preview);
    fs::rename(root / "saved-preview", preview);
    fs::remove(local);
    fs::create_directory_symlink(root / "other-bank", local);
    Check(!RestoreGameSaveArchive("Story", request, incoming, root / "linked-local.zip") &&
          Read(root / "other-bank/save4.dat") == "other game", "a linked ONS local target cannot absorb a restore");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto moved = library / "Elsewhere/Novel";
    Put(moved / "0.txt", "fixture");
    SaveLocationRequest moved_request{moved, user, "onscripter"};
    moved_request.managed_library = library;
    const fs::path sandbox = "/private/var/mobile/Containers/Data/Application";
    const auto old = sandbox / "12345678-1234-4abc-8def-123456789abc/Documents/Games/Elsewhere/Novel";
    const auto prior_bank = godot / "onscripter_saves" / OnsTestBankName(old);
    Put(prior_bank / "save1.dat", "old UUID");
    for (const auto &invalid : {old.parent_path() / "Sibling", sandbox / "invalid/Documents/Games/Elsewhere/Novel"}) {
        moved_request.prior_game_root = invalid;
        Put(godot / "onscripter_saves" / OnsTestBankName(invalid) / "save1.dat", "other title");
        Check(!ExportGameSaveArchive("Moved", moved_request, root / "wrong-prior.zip"),
              "ONS ignores a prior iOS card with a malformed UUID or a different managed suffix");
    }
    moved_request.prior_game_root = old;
    const auto prior_preview = user / "onscripter_saves" / OnsTestBankName(old);
    const auto prior_preview_alias = user / "onscripter_saves" / OnsTestBankName(old, true);
    const auto current_original = godot / "onscripter_saves" / OnsTestBankName(moved);
    Put(prior_preview / "save2.dat", "previous Preview");
    Put(prior_preview_alias / "save2.dat", "previous signed duplicate");
    Put(prior_preview_alias / "save3.dat", "previous signed Preview");
    Put(current_original / "save3.dat", "current Godot duplicate");
    Put(current_original / "save4.dat", "current Godot");
    Put(prior_bank / "save4.dat", "old Godot duplicate");
    Put(godot / "onscripter_saves" / OnsTestBankName(old, true) / "save5.dat", "old signed Godot");
    const auto archive = root / "prior.zip";
    const auto snapshot = root / "prior";
    Check(ExportGameSaveArchive("Moved", moved_request, archive) &&
          RestoreSaveArchive("Moved", "onscripter", {{"main", {snapshot}}}, archive, root / "unused-prior.zip") &&
          Read(snapshot / "save1.dat") == "old UUID" && Read(snapshot / "save2.dat") == "previous Preview" &&
          Read(snapshot / "save3.dat") == "previous signed Preview" && Read(snapshot / "save4.dat") == "current Godot" &&
          Read(snapshot / "save5.dat") == "old signed Godot" && Read(prior_bank / "save1.dat") == "old UUID" &&
          !fs::exists(moved / "savedata"), "validated old iOS ONS identity reads the bank in current Documents");
#endif
}

void ExerciseAppleBgiSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto library = godot / "Games";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto library = root / "Games";
#endif
    Check(BgiTestKey("/Games/BGI") == "c00a23ab228b9e80" && BgiTestKey("/Games/BGI", true) == "-3ff5dc54dd746180" &&
          BgiTestKey("/Games/Story") == "26c17101b7ec40b", "BGI uses unpadded unsigned provider and signed Godot keys");
    std::vector<fs::path> keys;
    AppendBgiSaveBankKeys(keys, "/Games/BGI");
    AppendBgiSaveBankKeys(keys, "/Games/Story");
    Check(keys == std::vector<fs::path>{"bgi/c00a23ab228b9e80", "bgi/-3ff5dc54dd746180", "bgi/26c17101b7ec40b"},
          "BGI shared bank keys use the engine's unpadded hash and historical spelling");
    fs::path game;
    for (int i = 0; i < 256; ++i) {
        game = library / std::to_string(i) / fs::u8path(u8"BGI 中文");
        if (BgiTestKey(game) != BgiTestKey(game, true)) break;
    }
    const auto key = BgiTestKey(game);
    const auto alias = BgiTestKey(game, true);
    Check(key != alias, "exercise distinct BGI provider and archive identities");
    const auto original = godot / "bgi" / key;
    const auto signed_original = godot / "bgi" / alias;
    const auto target = preview / "bgi" / key;
    const auto local = game / "savedata";
    SaveLocationRequest request{game, preview, "bgi"};
    request.managed_library = library;

    fs::create_directories(game);
    fs::permissions(game, fs::perms::owner_read | fs::perms::owner_exec);
    // Privileged test processes may still create directories despite the mode bits.
    std::error_code error;
    if (fs::create_directory(local, error)) {
        fs::remove(local);
        Put(local, "blocks mkdir");
    }
    Put(root / "other-title/BGI.gdb", "other game globals");
    fs::create_directories(original.parent_path());
    fs::create_directory_symlink(root / "other-title", original);
    Put(godot / "UserData/BGI.gdb", "unattributed shared globals");
    Check(ResolveBgiExportBank(game, godot).root == local,
          "Godot BGI export ignores redirected and unscoped app banks");
    Check(!ExportGameSaveArchive("Novel", request, root / "unsafe.zip"),
          "BGI cannot export the shared global database or another title through a linked original bank");
    fs::remove(original);
    Put(original / "BGI.gdb", "original globals");
    fs::permissions(original / "BGI.gdb", fs::perms::owner_read);
    const auto owner_writable = [](const fs::path &file) {
        return (fs::status(file).permissions() & fs::perms::owner_write) != fs::perms::none;
    };
    Put(original / "Novel01.sud", "original slot");
    Put(signed_original / "BGI.gdb", "signed archive alias");
    Check(ResolveBgiExportBank(game, godot).root == original && !fs::is_directory(local),
          "Godot BGI export prefers the populated unsigned app bank without creating local saves");
    const auto archive = root / "original.zip";
    const auto exported = ExportGameSaveArchive("Novel", request, archive);
    Check(exported && exported.count == 2 && !fs::is_directory(local) && !fs::exists(target),
          "BGI prelaunch export finds the original Apple hashed bank when savedata cannot be created");
    const auto check_original = [&](const fs::path &zip, const fs::path &snapshot) {
        const auto unpacked = RestoreSaveArchive("Novel", "bgi", {{"main", {snapshot}}}, zip, root / "unused.zip");
        Check(unpacked && unpacked.count == 2 && Read(snapshot / "BGI.gdb") == "original globals" &&
              Read(snapshot / "Novel01.sud") == "original slot", "BGI archive preserves the whole selected per-game bank");
    };
    check_original(archive, root / "exported");
    fs::rename(original, root / "held");
    Put(original / "cache/BGI.gdb", "disposable cache");
    Put(original / ".DS_Store", "directory metadata");
    Check(ResolveBgiExportBank(game, godot).root == signed_original,
          "Godot BGI export can read the historical signed bank when the unsigned bank contains only metadata and cache");
    Check(ResolveSaveLocations(request).for_export.at("main").root == signed_original,
          "BGI can read the signed Godot alias in the absence of the real unsigned bank");
    fs::remove_all(original);
    fs::rename(root / "held", original);
    const auto preview_alias = preview / "bgi" / alias;
    Put(preview_alias / "BGI.gdb", "signed Preview globals");
    Check(ResolveSaveLocations(request).for_export.at("main").root == preview_alias, "Preview BGI alias precedes original banks");
    Put(target / "BGI.gdb", "Preview globals");
    Check(ResolveSaveLocations(request).for_export.at("main").root == target,
          "populated native BGI Preview bank precedes its signed alias");
    fs::remove_all(target);
    fs::remove_all(preview_alias);

    const auto incoming = root / "incoming.zip";
    Put(root / "donor/Novel01.sud", "incoming slot");
    Check(static_cast<bool>(ExportSaveArchive("Novel", "bgi", {{"main", {root / "donor"}}}, incoming)),
          "create incoming BGI slot");
    const auto backup = root / "backup.zip";
    Check(!RestoreGameSaveArchive("Wrong", request, incoming, backup) && !fs::exists(target) && !fs::exists(backup),
          "invalid BGI restore cannot create a Preview bank or backup");
    const auto restored = RestoreGameSaveArchive("Novel", request, incoming, backup);
    Check(restored && restored.backed_up && Read(target / "BGI.gdb") == "original globals" &&
          Read(target / "Novel01.sud") == "incoming slot" && Read(original / "Novel01.sud") == "original slot" &&
          Read(original / "BGI.gdb") == "original globals" && Read(signed_original / "BGI.gdb") == "signed archive alias" &&
          !fs::is_directory(local), "BGI restores to the writable unsigned Preview bank and preserves original files");
    Check(owner_writable(target / "BGI.gdb") && !owner_writable(original / "BGI.gdb"),
          "BGI may update its copied Preview database while the original remains read-only");
    check_original(backup, root / "backed-up");
    fs::remove_all(target);
    fs::create_directory_symlink(root / "other-title", target);
    Check(RestoreGameSaveArchive("Novel", request, incoming, root / "unsafe-preview.zip").error == "unsafe_path" &&
          !fs::exists(root / "other-title/Novel01.sud"), "a linked active BGI Preview target cannot redirect writes");
    fs::remove(target);

    fs::permissions(game, fs::perms::owner_all);
    fs::remove(local); // A regular-file obstruction is only needed when running as root.
    const auto writable = ResolveSaveLocations(request);
    Check(writable.for_export.at("main").root == original && writable.for_restore.at("main").root == local &&
          RestoreGameSaveArchive("Novel", request, incoming, root / "writable-backup.zip") &&
          Read(local / "BGI.gdb") == "original globals" && Read(local / "Novel01.sud") == "incoming slot" &&
          owner_writable(local / "BGI.gdb") && !owner_writable(original / "BGI.gdb") && !fs::exists(target),
          "BGI restores a writable local database without changing the original read-only permissions");
    Put(target / "BGI.gdb", "new Preview globals");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local, "populated BGI local files take priority");
    Check(ResolveBgiExportBank(game, godot).root == local,
          "Godot BGI export preserves the existing local bank");
    fs::remove_all(local);
    Put(local / ".aether-bgi-migrated", "BGI save migration 1\n");
    Check(ResolveBgiExportBank(game, godot).root == local, "Godot BGI export keeps a local bank with the migration marker");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          RestoreGameSaveArchive("Novel", request, incoming, root / "clear-backup.zip") && !fs::exists(local / "BGI.gdb"),
          "the provider's BGI clear marker prevents historical globals returning on restore");
    fs::remove_all(local);
    fs::create_directory_symlink(root / "other-title", local);
    Check(ResolveBgiExportBank(game, godot).error == "unsafe_path", "Godot BGI export rejects a redirected local bank");
    Check(RestoreGameSaveArchive("Novel", request, incoming, root / "unsafe-local.zip").error == "unsafe_path" &&
          !fs::exists(root / "other-title/Novel01.sud"), "reject a local BGI bank redirected outside the title");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    fs::remove(local);
    fs::remove_all(target);
    fs::remove_all(original);
    fs::remove_all(signed_original);
    const fs::path containers = "/var/mobile/Containers/Data/Application";
    const auto suffix = game.lexically_relative(library);
    const auto old = containers / "12345678-1234-4abc-8def-123456789abc/Documents/Games" / suffix;
    const auto private_old = fs::u8path("/private" + old.generic_u8string());
    const auto prior_godot = godot / "bgi" / BgiTestKey(private_old);
    Put(prior_godot / "BGI.gdb", "previous container globals");
    for (const auto &wrong : {old.parent_path() / "Sibling", containers / "malformed/Documents/Games" / suffix}) {
        request.prior_game_root = wrong;
        Put(godot / "bgi" / BgiTestKey(wrong) / "BGI.gdb", "wrong identity");
        Check(!ExportGameSaveArchive("Novel", request, root / "invalid-prior.zip"),
              "a malformed or cross-title iOS card cannot select a previous BGI bank");
    }
    request.prior_game_root = old;
    Check(ResolveSaveLocations(request).for_export.at("main").root == prior_godot,
          "a validated iOS /var card finds its /private spelling in current Documents");
    Put(original / "BGI.gdb", "current original");
    Check(ResolveSaveLocations(request).for_export.at("main").root == original,
          "the current BGI title key precedes a previous iOS container's key");
    const auto prior_preview = preview / "bgi" / BgiTestKey(old);
    Put(prior_preview / "BGI.gdb", "prior Preview");
    request.prior_game_root = private_old;
    Check(ResolveSaveLocations(request).for_export.at("main").root == prior_preview && !fs::exists(local),
          "a validated /private card finds its lexical /var Preview bank before original Godot saves");
    Put(target / "BGI.gdb", "current Preview");
    Check(ResolveSaveLocations(request).for_export.at("main").root == target &&
          Read(prior_godot / "BGI.gdb") == "previous container globals", "current BGI Preview wins over prior Preview");
#endif
}

#if defined(AETHER_TEST_ADVHD_SAVE_LOCATOR)
void ExerciseAppleAdvhdLegacyLocator() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto game = root / "Games/Story";
    // The historical directory is keyed by unsigned FNV-1a of getAppInfo's "synthetic" ID.
    const auto key = "advhd-5107893566226572152";
    const auto original = godot / key;
    const auto current = preview / key;
    Put(game / "GameInfo.lua", "function getAppInfo() return 0, 640, 480, 'synthetic', 'test', 'Test Game' end");
    Put(game / "VariableSize.lua", "-- authored variable layout");
    Put(game / "VersionInfo.lua", "-- authored version");
    const auto selected = [&] { return AdvhdLegacySaveRoot(game, preview); };
    const auto encoded = [](const std::string &id) {
        aetherkiri::advhd::SaveRecord record;
        record.game_id = id;
        const auto bytes = aetherkiri::advhd::EncodeSave(record, 9);
        return std::string(bytes.begin(), bytes.end());
    };
    const auto slot = encoded("synthetic");
    const auto different_game = encoded("another-game");

    fs::create_directories(preview);
    Check(selected() == fs::path{}, "ADVHD leaves migration pending when no old bank is available");
    Put(godot / "advhd-1/0-1.advsave", "other title");
    Put(godot / "0-1.advsave", "unkeyed");
    fs::create_directory_symlink(godot / "advhd-1", original);
    Check(selected() == fs::path{}, "ADVHD ignores a linked old bank, unkeyed files and another title's ID");
    fs::remove(original);
    fs::create_directories(original);
    Check(selected() == fs::path{}, "an empty original ADVHD bank must not complete the migration");
    Put(original / ".DS_Store", "metadata");
    Put(original / "readme.txt", "unrelated");
    Put(original / "0-1.advsave.tmp", "incomplete save");
    fs::create_symlink(godot / "advhd-1/0-1.advsave", original / "0-1.advsave");
    Put(original / "0-0.advsave", "zero slot");
    Put(original / "5-1.advsave", "invalid mode");
    Put(original / "4-10001.advsave", "oversized slot");
    Put(original / "00-1.advsave", "padded mode");
    Put(original / "0-0001.advsave", "padded slot");
    Put(original / "auxiliary/sub/extra.txt", "nested auxiliary");
    Check(selected() == fs::path{}, "ADVHD ignores links, metadata, staged saves and out-of-range slots");
    fs::remove(original / "0-1.advsave");
    fs::remove_all(original / "auxiliary");
    Put(root / "elsewhere/notes.txt", "unrelated notes");
    fs::create_directory_symlink(root / "elsewhere", original / "auxiliary");
    Check(selected() == fs::path{}, "ADVHD cannot select records through a linked auxiliary directory");
    fs::remove(original / "auxiliary");
    for (const char *member : {"4-10000.advsave", "Save000", "auxiliary/records.DAT", "auxiliary/notes.TxT"}) {
        Put(original / member, std::string_view(member) == "4-10000.advsave" ? slot : "eligible member");
        Check(selected() == godot, "ADVHD recognizes the last slot, native common data and flat auxiliary files");
        fs::remove(original / member);
    }
    Put(original / "0-1.advsave", "damaged save");
    Put(original / "0-2.advsave", different_game);
    Put(original / "system.advstate", different_game);
    Check(selected() == fs::path{}, "corrupt or foreign saves cannot complete migration");
    Put(original / "0-1.advsave", slot);
    Put(original / "system.advstate", slot);
    fs::permissions(original / "0-1.advsave", fs::perms::owner_read);
    Check(selected() == godot && !fs::exists(game / "savedata") &&
          Read(original / "0-1.advsave") == slot,
          "ADVHD selects the authorized original application root for provider-owned import");
    fs::create_directories(root / "Games/Unidentified");
    Check(AdvhdLegacySaveRoot(root / "Games/Unidentified", preview) == fs::path{},
          "ADVHD cannot supply a historical bank without reading the selected game's own identity");
    Put(current / "system.advstate.tmp", "incomplete Preview");
    Check(selected() == godot, "an unfinished Preview bank does not hide original ADVHD progress");
    Put(current / "system.advstate", slot);
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    Check(selected() == godot, "iOS ADVHD retains its original source when Preview also contains saves");
#else
    Check(selected() == preview, "macOS ADVHD prefers a populated Preview bank before the original bank");
#endif
#if !defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto redirected = root / "Redirected Preview";
    fs::rename(preview, redirected);
    fs::create_directory_symlink(redirected, preview);
    Check(selected() == godot, "ADVHD ignores a redirected Preview root even with a matching regular profile");
    fs::remove(preview);
    fs::rename(redirected, preview);
#endif
    fs::remove_all(current);
    const SaveLocationRequest request{game, preview, "advhd"};
    const auto local = game / "savedata";
    Put(local / ".DS_Store", "metadata");
    const auto historical = ResolveSaveLocations(request);
    Check(historical.export_error.empty() && historical.restore_error.empty() &&
          historical.for_export.at("main").root == original &&
          historical.for_export.at("main").files == std::vector<std::string>{"0-1.advsave", "system.advstate"} &&
          historical.for_restore.at("main").root == local,
          "export the matching historical records and keep restore directed to game-local saves");
    const auto zip = root / "historical.zip";
    Check(ExportGameSaveArchive("ADVHD", request, zip).count == 2 &&
          !fs::exists(local / "0-1.advsave") && Read(original / "0-1.advsave") == slot,
          "export the original save without modifying either bank");
    Put(local / ".aether-advhd-migrated", "1\n");
    Check(ExportGameSaveArchive("ADVHD", request, root / "cleared.zip").error == "no_saves",
          "a cleared local bank must not resurrect old saves or export its marker");
    fs::remove_all(local);
    fs::create_directory_symlink(godot / "advhd-1", current);
    Check(selected() == godot, "a redirected Preview bank cannot supply another game's ADVHD saves");
    fs::create_directory_symlink(godot / "advhd-1", game / "savedata");
    Check(!selected().has_value(), "ADVHD rejects a linked writable destination before opening the provider");
}
#endif

#if defined(AETHER_TEST_CMVS_SAVE_LOCATOR)
void ExerciseAppleCmvsLegacyLocator() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto library = godot / "Games";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto library = root / "Games";
#endif
    Check(CmvsTestKey("/Games/Story") == "026c17101b7ec40b", "CMVS pads the unsigned canonical path FNV to 16 hex digits");
    fs::path game;
    for (int index = 0; index < 1024; ++index) {
        game = library / std::to_string(index) / fs::u8path(u8"CMVS 中文");
        if (CmvsTestKey(game).front() == '0') break;
    }
    const auto key = CmvsTestKey(game);
    Check(key.front() == '0', "exercise a CMVS legacy digest with a leading zero");
    const auto bank = godot / "cmvs" / key;
    fs::create_directories(game);
    const auto selected = root / "selected-folder";
    fs::create_directory_symlink(game, selected);
    SaveLocationRequest request{selected, preview, "cmvs"};
    request.managed_library = library;
    Put(godot / "cmvs" / CmvsTestKey(selected) / "save007.dat", "noncanonical selection");
    Put(godot / "cmvs" / BgiTestKey(game) / "system.dat", "unpadded key");
    Put(root / "other-title/system.dat", "different title");
    fs::create_directory_symlink(root / "other-title", bank);
    Check(AppleCmvsLegacySaveRoot(request).empty(), "CMVS rejects redirected banks and unrelated path identities");
    fs::remove(bank);
    Put(bank / ".cmvs-system.lock", "");
    Put(bank / ".DS_Store", "metadata");
    fs::create_symlink(root / "other-title/system.dat", bank / "save007.dat");
    Check(AppleCmvsLegacySaveRoot(request).empty(), "CMVS cannot use a lock, metadata or a linked slot as old progress");
    fs::remove(bank / "save007.dat");
    Put(bank / ".cmvs-legacy-imported", "1\n");
    Check(AppleCmvsLegacySaveRoot(request) == bank, "preserve a CMVS migration marker even if its slots were cleared");
    fs::remove(bank / ".cmvs-legacy-imported");
    Put(bank / "system.dat", "old system save");
    fs::permissions(bank / "system.dat", fs::perms::owner_read);
    Check(AppleCmvsLegacySaveRoot(request) == bank && Read(bank / "system.dat") == "old system save" &&
          !fs::exists(game / "savedata") && !fs::exists(preview), "CMVS lookup resolves read-only original progress without writes");
    auto invalid_root = request;
    invalid_root.user_root = support / "Unrelated App";
    Check(AppleCmvsLegacySaveRoot(invalid_root).empty(), "only the authorized Apple Preview may discover the old CMVS bank");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    fs::remove_all(bank);
    request.game_root = game;
    const fs::path containers = "/var/mobile/Containers/Data/Application";
    const auto suffix = game.lexically_relative(library);
    const auto old = containers / "12345678-1234-4abc-8def-123456789abc/Documents/Games" / suffix;
    const auto private_old = fs::u8path("/private" + old.generic_u8string());
    const auto prior = godot / "cmvs" / CmvsTestKey(private_old);
    const auto alias = godot / "cmvs" / CmvsTestKey(old);
    Put(prior / "system.dat", "old canonical container");
    Put(alias / "save007.dat", "old lexical card spelling");
    for (const auto &bad : {old.parent_path() / "Sibling", containers / "invalid/Documents/Games" / suffix}) {
        request.prior_game_root = bad;
        Put(godot / "cmvs" / CmvsTestKey(bad) / "system.dat", "unrelated bank");
        Check(AppleCmvsLegacySaveRoot(request).empty(), "CMVS rejects crossed title paths and malformed old container UUIDs");
    }
    request.prior_game_root = old;
    Check(AppleCmvsLegacySaveRoot(request) == prior, "CMVS looks up the provider's canonical iOS digest before the lexical alias");
    Put(bank / "save001.dat", "current container");
    Check(AppleCmvsLegacySaveRoot(request) == bank, "CMVS prefers the current Apple game key over its previous container");
    fs::remove_all(bank);
    fs::remove_all(prior);
    request.prior_game_root = private_old;
    Check(AppleCmvsLegacySaveRoot(request) == alias, "CMVS accepts the validated lexical iOS key inside current Documents");
#endif
}
#endif

void ExerciseAppleCmvsArchive() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto game = root / "Games/CMVS";
    const auto preview = support / "Aether ONS Preview";
    fs::create_directories(game);
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    Put(godot / "cmvs" / CmvsTestKey(game) / "system.dat", "historical progress");
    const SaveLocationRequest request{game, preview, "cmvs"};
    const auto local = game / "savedata";
    const auto locations = ResolveSaveLocations(request);
    Check(locations.for_export.at("main").root == local && locations.for_restore.at("main").root == local &&
          locations.migration_sources.empty() && ExportGameSaveArchive("CMVS", request, root / "old.zip").error == "no_saves" &&
          !fs::exists(local), "CMVS archive exchange remains game-local before provider startup");
    Put(local / "save001.dat", "local slot");
    const auto zip = root / "local.zip";
    const auto snapshot = root / "snapshot";
    const auto exported = ExportGameSaveArchive("CMVS", request, zip);
    Check(exported && exported.count == 1 &&
          RestoreSaveArchive("CMVS", "cmvs", {{"main", {snapshot}}}, zip, root / "unused.zip") &&
          Read(snapshot / "save001.dat") == "local slot" && !fs::exists(snapshot / "system.dat"),
          "CMVS ZIP contains only game-local progress");
}

void ExerciseCmvsExport() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto user = root / "Godot";
    const auto game = root / fs::u8path(u8"CMVS 中文");
    fs::create_directories(game);
    const auto alias = root / "Selected";
    fs::create_directory_symlink(game, alias);
    const auto local = game / "savedata";
    const auto bank = user / "cmvs" / CmvsTestKey(game);
    Put(user / "cmvs" / CmvsTestKey(alias) / "save008.dat", "wrong lexical bank");
    Check(CmvsSaveBankPath(user, "/Games/Story") == user / "cmvs/026c17101b7ec40b" &&
          ResolveCmvsExportBank(alias, user).error == "no_saves",
          "CMVS uses the 16-digit canonical game identity for export");

    Put(bank / "system.dat", "legacy system data");
    Put(bank / "save000.bak", "portable system backup");
    Put(bank / "save999.dat", "legacy slot");
    Put(bank / "cvns.cfg.bak", "portable configuration");
    Put(bank / "save001.bak", "unknown slot extension");
    Put(bank / ".cmvs-system.lock", "");
    Put(bank / ".cmvs-legacy-imported", "1\n");
    Put(bank / ".cmvs-import-historical.tmp", "host-only source path");
    Put(bank / ".cmvs-system-1-0.tmp", "uncommitted data");
    Put(bank / "font-faces/file-cache", "nonportable font metadata");
    const auto old = ResolveCmvsExportBank(alias, user);
    Check(old.root == bank && old.files == std::vector<std::string>{"cvns.cfg.bak", "save000.bak", "save999.dat", "system.dat"} &&
          Read(bank / "system.dat") == "legacy system data" && !fs::exists(local),
          "CMVS export finds only provider-owned portable files without touching the original bank");

    Put(local / ".cmvs-legacy-imported", "1\n");
    Check(ResolveCmvsExportBank(alias, user).error == "no_saves",
          "CMVS export does not revive historical saves for a cleared local bank");
    Put(local / "save123.dat", "current slot");
    Put(local / "cmvs.cfg", "current options");
    const auto current = ResolveCmvsExportBank(alias, user);
    Check(current.root == local && current.files == std::vector<std::string>{"cmvs.cfg", "save123.dat"},
          "CMVS exports local progress independently of the old bank");
    fs::create_symlink(bank / "system.dat", local / "system.dat");
    Check(ResolveCmvsExportBank(alias, user).error == "unsafe_path", "CMVS export rejects a redirected portable file");
    fs::remove_all(local);
    fs::remove_all(bank);
    fs::create_directory_symlink(user / "cmvs" / CmvsTestKey(alias), bank);
    Check(ResolveCmvsExportBank(alias, user).error == "unsafe_path", "CMVS export rejects a redirected application bank");
}

void ExerciseAppleRfvpSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto library = godot / "Games";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto library = root / "Games";
#endif
    const auto game = library / fs::u8path(u8"Studio/RFVP 中文");
    const fs::path episode = "chapter/Episode.HCB";
    const auto legacy = [&](const fs::path &storage, const fs::path &identity) {
        return storage / "rfvp" / RfvpTestKey(identity, identity / episode, "UTF8");
    };
    const auto original = legacy(godot, game);
    const auto current = legacy(preview, game);
    const auto local = game / "savedata/rfvp" / RfvpTestKey({}, episode, "UTF8");
    const fs::path slot = "save/rfvp_s000.bin";
    const fs::path global = "save/rfvp_global.bin";
    SaveLocationRequest request{game, preview, "rfvp", "Other.hcb", episode.generic_u8string(), {}, "gbk", library};
    Put(game / episode, "selected HCB");
    Put(game / "Other.hcb", "unselected HCB");
    Put(game / "aether_config.json", R"({"text":{"encoding":"UTF-8"}})");
    Check(RfvpTestKey({}, "input.hcb", "ShiftJIS") == "03039d9aee24b3a8", "real RFVP portable slot identity");

    Put(godot / "rfvp" / RfvpTestKey(game, game / "Other.hcb", "UTF8") / slot, "wrong script");
    Put(godot / "rfvp" / RfvpTestKey(game, game / episode, "GBK") / slot, "wrong codec");
    Put(legacy(godot, library / "Other title") / slot, "wrong game");
    Put(root / "outside" / slot, "redirected");
    fs::create_directories(original);
    fs::create_directory_symlink(root / "outside/save", original / "save");
    Check(!ExportGameSaveArchive("Novel", request, root / "unrelated.zip"),
          "RFVP ignores linked source storage and keys for another script, encoding or game");
    fs::remove(original / "save");
    Put(original / slot, "Godot slot");
    Put(original / global, "Godot globals");
    Put(original / "save/extensionless", "flat attachment");
    Put(original / "save/nested/other.bin", "outside flat slots");
    Put(original / "outside-save.bin", "outside save folder");
    fs::create_symlink(root / "outside" / slot, original / "save/linked.bin");
    Put(current / "save/unfinished/staged", "incomplete Preview");
    const auto archive = root / "before-play.zip";
    const auto first = ExportGameSaveArchive("Novel", request, archive);
    Check(first && first.count == 3 && !fs::exists(local),
          "RFVP prelaunch export finds only flat regular files in the original Apple bank");
    const auto check_original_zip = [&](const fs::path &zip, const fs::path &snapshot) {
        const auto result = RestoreSaveArchive("Novel", "rfvp", {{"main", {snapshot}}}, zip, root / "unused.zip");
        Check(result && result.count == 3 && Read(snapshot / slot) == "Godot slot" &&
              Read(snapshot / global) == "Godot globals" && Read(snapshot / "save/extensionless") == "flat attachment",
              "RFVP archive preserves the original save/ hierarchy and exact selected file bytes");
    };
    check_original_zip(archive, root / "exported");

    // Direct-open uses the HCB parent as its game root. The card still supplies the text configuration.
    auto direct = request;
    direct.startup_script.clear();
    direct.launch_file = episode.generic_u8string();
    const auto chapter = game / episode.parent_path();
    const auto direct_source = godot / "rfvp" / RfvpTestKey(chapter, game / episode, "UTF8");
    const auto direct_target = chapter / "savedata/rfvp" / RfvpTestKey({}, episode.filename(), "UTF8");
    Put(direct_source / slot, "direct HCB slot");
    const auto direct_locations = ResolveSaveLocations(direct);
    Check(direct_locations.for_export.at("main").root == direct_source &&
          direct_locations.for_restore.at("main").root == direct_target && !fs::exists(direct_target),
          "direct nested RFVP selection matches the provider's HCB parent and the card's encoding");

    Put(current / slot, "Preview slot");
    const auto preview_zip = root / "preview.zip";
    const auto preferred = ExportGameSaveArchive("Novel", request, preview_zip);
    Check(preferred && preferred.count == 1 &&
          RestoreSaveArchive("Novel", "rfvp", {{"main", {root / "preview-result"}}}, preview_zip, root / "unused.zip") &&
          Read(root / "preview-result" / slot) == "Preview slot", "populated RFVP Preview bank wins in full");
    fs::remove(current / slot);

    const auto incoming = root / "incoming.zip";
    Put(root / "donor" / slot, "imported slot");
    Check(static_cast<bool>(ExportSaveArchive("Novel", "rfvp", {{"main", {root / "donor"}}}, incoming)),
          "create incoming RFVP archive");
    const auto backup = root / "before-import.zip";
    Check(RestoreGameSaveArchive("Novel", request, incoming, backup).error == "launch_required" &&
          !fs::exists(backup) && !fs::exists(local), "absent portable RFVP bank still requires first launch");
    fs::create_directories(local);
    Check(!RestoreGameSaveArchive("Different title", request, incoming, backup) &&
          fs::is_empty(local) && !fs::exists(backup), "invalid RFVP import cannot seed even an existing empty bank");
    const auto restored = RestoreGameSaveArchive("Novel", request, incoming, backup);
    Check(restored && restored.backed_up && Read(local / slot) == "imported slot" &&
          Read(local / global) == "Godot globals" && Read(local / "save/extensionless") == "flat attachment" &&
          fs::is_regular_file(local / ".aether-local-bank-v1") && !fs::exists(local / "save/linked.bin") &&
          !fs::exists(local / "save/nested") && !fs::exists(local / "outside-save.bin") &&
          Read(original / slot) == "Godot slot" && Read(original / global) == "Godot globals" &&
          fs::is_symlink(original / "save/linked.bin"), "restore and migrate RFVP without changing original files");
    check_original_zip(backup, root / "backed-up");

    fs::remove_all(local / "save");
    Check(!ExportGameSaveArchive("Novel", request, root / "cleared.zip"),
          "RFVP portable marker alone keeps a deliberately cleared bank authoritative");
    fs::remove(local / ".aether-local-bank-v1");
    fs::create_directory(local / "save");
    const auto after_clear = root / "after-clear.zip";
    const auto clear_restore = RestoreGameSaveArchive("Novel", request, incoming, after_clear);
    Check(clear_restore && !clear_restore.backed_up && !fs::exists(after_clear) &&
          !fs::exists(local / global), "even an empty save subdirectory prevents RFVP reimport");
    fs::remove_all(local);
    fs::create_directory_symlink(root / "outside", local);
    Check(!RestoreGameSaveArchive("Novel", request, incoming, root / "unsafe.zip") &&
          Read(root / "outside" / slot) == "redirected", "RFVP cannot write through a linked portable bank");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    fs::remove(local);
    fs::remove_all(original);
    const fs::path sandbox = "/private/var/mobile/Containers/Data/Application";
    const auto old = sandbox / "12345678-1234-4abc-8def-123456789abc/Documents/Games" / game.lexically_relative(library);
    const auto prior_original = legacy(godot, old);
    Put(prior_original / slot, "last container");
    for (const auto &bad : {old.parent_path() / "Sibling", sandbox / "bad-uuid/Documents/Games" / game.lexically_relative(library)}) {
        request.prior_game_root = bad;
        Put(legacy(godot, bad) / slot, "other container");
        Check(!ExportGameSaveArchive("Novel", request, root / "bad-prior.zip"),
              "RFVP rejects malformed UUIDs and mismatched managed game names");
    }
    request.prior_game_root = old;
    const auto prior_preview = legacy(preview, old);
    Check(ResolveSaveLocations(request).for_export.at("main").root == prior_original,
          "RFVP uses the validated prior root and its relative HCB only to hash the bank in current Documents");
    request.prior_game_root = fs::path(old.generic_u8string().substr(std::string("/private").size()));
    Check(ResolveSaveLocations(request).for_export.at("main").root == prior_original,
          "a validated /var iOS card matches the /private/var identity canonicalized by RFVP");
    Put(original / slot, "current Godot");
    Check(ResolveSaveLocations(request).for_export.at("main").root == original,
          "current RFVP Godot identity precedes a validated previous container");
    Put(prior_preview / slot, "prior Preview");
    Check(ResolveSaveLocations(request).for_export.at("main").root == prior_preview,
          "an established prior Preview RFVP bank precedes Godot banks");
    Put(current / slot, "current Preview");
    Check(ResolveSaveLocations(request).for_export.at("main").root == current &&
          Read(prior_original / slot) == "last container" && !fs::exists(local),
          "current RFVP Preview identity precedes prior Preview without changing the originals");
#endif
}

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
void ExerciseIosDedicatedSaveSync() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto library = root / "Documents/Games";
    const auto user = root / "Library/Application Support/Aether ONS Preview";
    const auto tyrano = library / "Tyrano";
    const auto renpy = library / "RenPy";
    const auto resolve = [&](const fs::path &game, const char *runtime) -> json {
        auto *raw = aether_save_sync_route_ios_dedicated_game(game.c_str(), user.c_str(), runtime);
        Check(raw != nullptr, "dedicated inspection returns JSON");
        const auto result = json::parse(raw, nullptr, false);
        aether_save_exchange_free(raw);
        Check(result.is_object(), "dedicated inspection returns a JSON object");
        return result;
    };
    const auto expect_portable = [&](const fs::path &game, const char *runtime) {
        Check(resolve(game, runtime) == json{{"path", (game / "savedata").generic_u8string()},
                                             {"game", game.filename().generic_u8string()},
                                             {"bank", "savedata"}},
              "dedicated sync returns the actual portable bank");
    };
    const auto expect_ineligible = [&](const fs::path &game, const char *runtime, const char *reason) {
        Check(resolve(game, runtime) == json{{"reason", reason}}, "dedicated sync rejects the ineligible bank");
    };

    for (const auto &marker : {"index.html", "tyrano/tyrano.js", "tyrano/plugins/kag/kag.js", "data/system/Config.tjs"}) {
        Put(tyrano / marker, "QA");
    }
    expect_portable(tyrano, "tyranoscript");
    Check(!fs::exists(tyrano / "savedata"), "a new Tyrano bank can sync without creating local files");
    Check(!fs::exists(user), "dedicated inspection does not create Preview storage");
    expect_ineligible(tyrano / "index.html", "tyranoscript", "invalid_project");
    expect_ineligible(tyrano, "kirikiri", "unsupported_runtime");
    Check(aether_save_sync_route_ios_game(tyrano.c_str(), "tyranoscript", nullptr) == nullptr,
          "the original native-player route remains unchanged");

    const auto tyrano_storage = tyrano / "savedata/tyranoscript/local_storage.json";
    Put(tyrano_storage, R"({"progress":"QA"})");
    expect_portable(tyrano, "tyranoscript");
    Check(Read(tyrano_storage) == R"({"progress":"QA"})", "inspection preserves the committed Tyrano store");
    fs::remove(tyrano_storage);
    Put(root / "external.json", "{}");
    fs::create_symlink(root / "external.json", tyrano_storage);
    expect_ineligible(tyrano, "tyranoscript", "unsafe_path");
    Check(Read(root / "external.json") == "{}", "the selected storage cannot link outside its bank");
    fs::remove(tyrano_storage);
    fs::remove(tyrano / "index.html");
    Put(root / "external.html", "<html></html>");
    fs::create_symlink(root / "external.html", tyrano / "index.html");
    expect_ineligible(tyrano, "tyranoscript", "invalid_project");

    Put(renpy / "game/script.rpy", "label start:");
    if (!aether_renpy_flutter_available()) {
        expect_ineligible(renpy, "renpy", "player_unavailable");
        return;
    }
    expect_portable(renpy, "renpy");
    const auto portable = renpy / "savedata";
    Check(!fs::exists(portable), "a new Ren'Py bank can sync without creating local files");
    const auto preview = user / "renpy_saves" / GodotSha256(renpy.generic_u8string());
    Put(preview / "slot.save", "preview");
    expect_ineligible(renpy, "renpy", "save_location_unavailable");
    Check(!fs::exists(portable) && Read(preview / "slot.save") == "preview",
          "inspection must neither migrate the active Ren'Py Preview bank nor create a misleading empty bank");
    Put(portable / "slot.save", "portable");
    expect_portable(renpy, "renpy");
    Check(Read(portable / "slot.save") == "portable" && Read(preview / "slot.save") == "preview",
          "the established portable bank is authoritative and both copies are preserved");
}
#endif

void ExerciseAppleRenpySaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
    const auto game = godot / "Games/RenPy Story";
    const auto key = GodotSha256("user://Games/RenPy Story");
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
    const auto game = root / "External/RenPy Story";
    const auto key = GodotSha256(game.generic_u8string());
#endif
    const auto original = godot / "renpy_saves" / key;
    const auto preview_bank = preview / "renpy_saves" / GodotSha256(game.generic_u8string());
    const auto local = game / "savedata";
    const SaveLocationRequest request{game, preview, "renpy"};
    constexpr auto slot = "1-1-LT1.save";
    const std::vector<std::string> files{slot, "security_keys.txt", "persistent", "_engine/compiled/script.rpyc"};
    const auto write_bank = [&](const fs::path &bank, const std::string &generation) {
        for (const auto &file : files) Put(bank / file, generation + "/" + file);
    };
    const auto check_bank = [&](const fs::path &bank, const std::string &generation) {
        for (const auto &file : files) {
            Check(Read(bank / file) == generation + "/" + file,
                  "keep the Ren'Py slot and its matching sidecars together: " + file);
        }
    };

    Put(game / "game/script.rpy", "label start:");
    Put(preview_bank / ".DS_Store", "ignored metadata");
    Put(preview_bank / ".aether-save-stage-old" / slot, "unfinished write");
    const auto other = godot / "renpy_saves" / GodotSha256("user://Games/Other Story");
    write_bank(other, "other game");
    fs::create_directory_symlink(other, original);
    Check(!ExportGameSaveArchive("Story", request, root / "linked.zip") && !fs::exists(local),
          "a linked original Ren'Py bank cannot import another game's signed slots");
    fs::remove(original);
    Put(original / ".aether-renpy-migrated", "old migration marker");
    Check(!ExportGameSaveArchive("Story", request, root / "marker.zip") && !fs::exists(local),
          "an original Ren'Py migration marker alone does not establish a recoverable bank");
    fs::remove(original / ".aether-renpy-migrated");

    write_bank(original, "first");
    const auto archive = root / "first.zip";
    const auto exported = ExportGameSaveArchive("Story", request, archive);
    const auto snapshot = root / "exported";
    Check(exported && exported.count == files.size() && !fs::exists(local) &&
          RestoreSaveArchive("Story", "renpy", {{"main", {snapshot}}}, archive, root / "unused.zip"),
          "prelaunch Ren'Py export reads the complete original Apple bank despite an unfinished Preview");
    check_bank(snapshot, "first");
    check_bank(original, "first");

    write_bank(original, "second");
    const auto backup = root / "previous.zip";
    Check(!RestoreGameSaveArchive("Wrong title", request, archive, backup) &&
          !fs::exists(local) && !fs::exists(backup),
          "a rejected Ren'Py archive cannot seed a bank or create a backup");
    const auto restored = RestoreGameSaveArchive("Story", request, archive, backup);
    const auto previous = root / "previous";
    Check(restored && restored.backed_up &&
          RestoreSaveArchive("Story", "renpy", {{"main", {previous}}}, backup, root / "unused-backup.zip"),
          "first Ren'Py restore backs up the complete original bank before replacing progress");
    check_bank(local, "first");
    check_bank(previous, "second");
    check_bank(original, "second");

    write_bank(preview_bank, "preview");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local,
          "a populated local Ren'Py bank takes priority over Preview and original saves");
    for (const auto &file : files) fs::remove(local / file);
    Check(fs::is_regular_file(local / ".aether-renpy-migrated") &&
          ResolveSaveLocations(request).for_export.at("main").root == local,
          "a cleared local Ren'Py bank keeps its authority over both older banks");

    fs::remove_all(local);
    const auto selected = ResolveSaveLocations(request);
    Check(selected.for_export.at("main").root == preview_bank && selected.for_restore.at("main").root == preview_bank,
          "an established writable Ren'Py Preview bank stays in place for export and restore");
    const auto preview_backup = root / "previous-preview.zip";
    const auto to_preview = RestoreGameSaveArchive("Story", request, archive, preview_backup);
    Check(to_preview && to_preview.backed_up && !fs::exists(local) &&
          RestoreSaveArchive("Story", "renpy", {{"main", {root / "previous-preview"}}}, preview_backup,
                             root / "unused-preview.zip"),
          "restoring an established Ren'Py Preview bank backs it up and leaves game-local storage absent");
    check_bank(preview_bank, "first");
    check_bank(root / "previous-preview", "preview");
    check_bank(original, "second");

    for (const auto &file : files) fs::remove(preview_bank / file);
    Put(preview_bank / ".aether-renpy-migrated", "intentional clear");
    Check(ResolveSaveLocations(request).for_export.at("main").root == preview_bank,
          "a cleared Ren'Py Preview bank does not resurrect the original Apple slots");
    fs::remove(preview_bank / ".aether-renpy-migrated");
    Put(local, "blocked");
    const auto fallback_backup = root / "fallback.zip";
    const auto fallback = RestoreGameSaveArchive("Story", request, archive, fallback_backup);
    Check(fallback && fallback.backed_up && Read(local) == "blocked" &&
          RestoreSaveArchive("Story", "renpy", {{"main", {root / "fallback-backup"}}}, fallback_backup,
                             root / "unused-fallback.zip"),
          "a blocked local Ren'Py bank seeds writable Preview before backing up and restoring");
    check_bank(preview_bank, "first");
    check_bank(root / "fallback-backup", "second");
    check_bank(original, "second");
}

void ExerciseAppleTyranoSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    constexpr auto json_file = "local_storage.json";
    constexpr auto bak = "local_storage.json.bak";
    constexpr auto pending = "local_storage.json.new";
    const auto game = godot / "Games/Story";
    const auto source = godot / "tyrano_saves" / GodotSha256("user://Games/Story");
    const auto preview_key = GodotSha256(game.generic_u8string());
    const auto preview_bank = preview / "tyrano_saves" / preview_key;
    const auto local = game / "savedata/tyranoscript";
    const SaveLocationRequest request{game, preview, "tyranoscript"};
    Put(game / "index.html", "fixture");
    Put(godot / "tyrano_saves" / preview_key / json_file, R"({"slot":"wrong identity"})");
    Put(preview_bank / pending, R"({"slot":"unfinished preview"})");
    Put(source / pending, R"({"slot":"unfinished original"})");
    Put(root / "outside.json", R"({"slot":"other game"})");
    fs::create_symlink(root / "outside.json", source / json_file);
    fs::create_symlink(root / "outside.json", source / bak);
    Check(!ExportGameSaveArchive("Story", request, root / "linked.zip") && !fs::exists(local),
          "Tyrano ignores an incorrect original hash, unfinished writes and linked storage files");
    fs::remove(source / json_file);
    fs::remove(source / bak);

    constexpr auto first = R"({"slot":"original checkpoint"})";
    Put(source / bak, first);
    const auto archive = root / "first.zip";
    const auto exported = ExportGameSaveArchive("Story", request, archive);
    const auto snapshot = root / "first-export";
    Check(exported && exported.count == 1 && !fs::exists(local) &&
          RestoreSaveArchive("Story", "tyranoscript", {{"main", {snapshot}}}, archive, root / "unused.zip") &&
          Read(snapshot / json_file) == first && Read(source / bak) == first,
          "prelaunch Tyrano export reads the committed original backup under the portable Godot identity");

    constexpr auto second = R"({"slot":"second checkpoint"})";
    constexpr auto interrupted = R"({"slot":"interrupted replacement"})";
    Put(source / bak, second);
    Put(source / json_file, interrupted);
    const auto backup = root / "before-restore.zip";
    const auto restored = RestoreGameSaveArchive("Story", request, archive, backup);
    const auto previous = root / "before-restore";
    const auto unpacked = RestoreSaveArchive("Story", "tyranoscript", {{"main", {previous}}}, backup,
                                             root / "unused-backup.zip");
    Check(restored && restored.backed_up && Read(local / json_file) == first &&
          unpacked && unpacked.count == 1 && Read(previous / json_file) == second &&
          Read(source / bak) == second && Read(source / json_file) == interrupted &&
          Read(source / pending) == R"({"slot":"unfinished original"})",
          "first Tyrano restore backs up the committed WebView state and changes only the game-local bank");
    Put(preview_bank / json_file, R"({"slot":"later preview"})");
    Check(PrepareTyranoStorage(game, preview) == local / json_file && Read(local / json_file) == first,
          "an existing local Tyrano checkpoint wins over both Apple application banks");
    fs::remove(local / json_file);
    Check(PrepareTyranoStorage(game, preview) == local / json_file && !fs::exists(local / json_file) &&
          !ExportGameSaveArchive("Story", request, root / "cleared.zip"),
          "cleared local Tyrano storage stays empty after launch and export");

    const auto external = root / "External Story";
    Put(external / "index.html", "fixture");
    const auto absolute_key = fs::path("tyrano_saves") / GodotSha256(external.generic_u8string());
    const auto original = godot / absolute_key;
    const auto external_local = external / "savedata/tyranoscript";
    Put(original / json_file, first);
    fs::create_directories(preview / absolute_key);
    Check(PrepareTyranoStorage(external, preview) == external_local / json_file &&
          Read(external_local / json_file) == first && Read(original / json_file) == first,
          "unplayed external Tyrano games locate the original absolute-path hash despite an empty Preview");
    fs::remove_all(external_local);
    Put(preview / absolute_key / bak, second);
    Check(PrepareTyranoStorage(external, preview) == external_local / json_file &&
          Read(external_local / json_file) == second && Read(original / json_file) == first,
          "a committed Preview backup takes priority over original Apple Tyrano storage");
}

void ExerciseAppleKaGuYaSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "External Game";
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    fs::create_directories(game);
    const SaveLocationRequest request{game, preview, "kaguya"};
    const auto slot = fs::path("Save/qsave01.dat");
    const auto key = fs::path("kaguya") / GodotSha256(game.generic_u8string());
    const auto source = godot / key;
    const auto target = preview / key;
    const auto archive = root / "old-slots.zip";
    const auto unrelated = godot / "kaguya" / GodotSha256((root / "Other Game").generic_u8string());
    Put(unrelated / slot, "another game's slot");
    Check(!ExportGameSaveArchive("KaGuYa", request, archive),
          "another game's hashed Godot KaGuYa bank cannot supply an export");
    fs::create_directory_symlink(unrelated, source);
    Check(!ExportGameSaveArchive("KaGuYa", request, archive) && !fs::exists(target),
          "a linked original KaGuYa bank cannot supply an export");
    fs::remove(source);

    Put(source / slot, "original slot");
    Put(source / "slot-0.json", "original sidecar");
    const auto locations = ResolveSaveLocations(request);
    Check(locations.for_export.at("main").root == source && locations.for_restore.at("main").root == target,
          "first KaGuYa export reads the exact Godot path hash while restore targets Flutter storage");
    const auto exported = ExportGameSaveArchive("KaGuYa", request, archive);
    Check(exported && exported.count == 2 && !fs::exists(target) && Read(source / slot) == "original slot",
          "prelaunch KaGuYa export includes the native slot and its sidecar without seeding storage");

    Put(source / slot, "newer Godot slot");
    const auto backup = root / "previous.zip";
    Check(RestoreGameSaveArchive("KaGuYa", request, archive, backup) &&
          Read(target / slot) == "original slot" && Read(target / "slot-0.json") == "original sidecar" &&
          Read(source / slot) == "newer Godot slot" && Read(source / "slot-0.json") == "original sidecar",
          "a first KaGuYa restore writes to the preview bank and preserves the original saves");
    const auto snapshot = root / "snapshot";
    Check(RestoreSaveArchive("KaGuYa", "kaguya", {{"main", {snapshot}}}, backup, root / "unused.zip") &&
          Read(snapshot / slot) == "newer Godot slot",
          "KaGuYa restore backs up the previous Godot bank before applying the archive");

    fs::remove_all(target);
    Check(PrepareKaGuYaWritableRoot(request) == target && Read(target / slot) == "newer Godot slot" &&
          Read(target / "slot-0.json") == "original sidecar" && Read(source / slot) == "newer Godot slot",
          "first KaGuYa playback copies the full original bank to the preview writable root");
    Put(target / slot, "new Flutter slot");
    Check(PrepareKaGuYaWritableRoot(request) == target && Read(target / slot) == "new Flutter slot" &&
          ResolveSaveLocations(request).for_export.at("main").root == target,
          "an existing Flutter KaGuYa bank wins during playback and export");
    fs::remove_all(target / "Save");
    fs::remove(target / "slot-0.json");
    Check(PrepareKaGuYaWritableRoot(request) == target && !fs::exists(target / slot) &&
          !ExportGameSaveArchive("KaGuYa", request, root / "cleared.zip"),
          "deleting all migrated KaGuYa slots does not resurrect Godot progress");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto library = root / "Documents/Games";
    SaveLocationRequest moved{library / "Collection/Moon", preview, "kaguya"};
    moved.managed_library = library;
    moved.prior_game_root = "/private/var/mobile/Containers/Data/Application/"
                            "12345678-1234-4abc-8def-123456789abc/Documents/Games/Collection/Moon";
    const auto old_bank = godot / "kaguya/f88d4776122c8c0e937fe2d41f9b8d9bf9076528f78c520d3a22d64cf604b5a3";
    const auto stable = preview / "kaguya" / GodotSha256("managed:Collection/Moon");
    Put(old_bank / slot, "old UUID checkpoint");
    fs::create_directories(moved.game_root);
    auto other = moved;
    other.game_root = library / "Other/Moon";
    fs::create_directories(other.game_root);
    Check(!ExportGameSaveArchive("KaGuYa", other, root / "other.zip"),
          "a managed KaGuYa card cannot claim an existing Godot bank for a different collection");
    Check(ResolveSaveLocations(moved).for_export.at("main").root == old_bank &&
          PrepareKaGuYaWritableRoot(moved) == stable && Read(stable / slot) == "old UUID checkpoint" &&
          Read(old_bank / slot) == "old UUID checkpoint",
          "a valid prior iOS card path locates its Godot bank and migrates to the stable managed bank");

    fs::remove_all(stable);
    fs::create_directories(stable);
    const auto current_preview = preview / "kaguya" / GodotSha256(moved.game_root.generic_u8string());
    fs::create_directories(current_preview);
    const auto prior_preview = preview / old_bank.lexically_relative(godot);
    Put(prior_preview / slot, "newer Flutter checkpoint");
    Check(ResolveSaveLocations(moved).for_export.at("main").root == prior_preview &&
          PrepareKaGuYaWritableRoot(moved) == stable && Read(stable / slot) == "newer Flutter checkpoint" &&
          Read(prior_preview / slot) == "newer Flutter checkpoint" && Read(old_bank / slot) == "old UUID checkpoint",
          "empty current iOS banks preserve a populated prior Flutter bank ahead of the matching Godot bank");
#endif
}

void ExerciseAppleSystemCSaves() {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "SystemC Story";
    const auto support = root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    // Godot hashes the simplified absolute game directory and takes 24 hex digits.
    const auto relative = fs::path("systemc_games") / GodotSha256(game.generic_u8string()).substr(0, 24);
    const auto source = godot / relative / "systemc";
    const auto preview_bank = preview / relative / "systemc";
    const auto local = game / "savedata";
    fs::create_directories(game);
    const SaveLocationRequest request{game, preview, "systemc"};
    Check(SystemCLegacyWritableRoot(root / "unused/../SystemC Story/.", preview) == preview_bank.parent_path(),
          "SystemC hashes the lexically simplified game root using the first 24 SHA-256 digits");
    constexpr auto global = R"({"program":"ce97fa7f19d17d6f","version":1})";
    Put(godot / "systemc_games/another-title/systemc/global.json", global);
    Check(SystemCLegacyWritableRoot(request.game_root, preview) == preview_bank.parent_path(),
          "another Godot SystemC installation cannot supply the current game's saves");
    Put(source / "global.json", global);
    Put(source / "slot-1.json", R"({"checkpoint":"old"})");
    Check(SystemCLegacyWritableRoot(request.game_root, preview) == source.parent_path(),
          "first SystemC launch passes the original Godot bank to the provider");
    const auto archive = root / "saves.zip";
    const auto exported = ExportGameSaveArchive("SystemC", request, archive);
#if defined(AETHER_TEST_SYSTEMC_EXPORT)
    Check(exported.error == "no_saves" && !fs::exists(local),
          "SystemC export refuses an unverified legacy program for an unplayable directory");
    Check(static_cast<bool>(ExportSaveArchive("SystemC", "systemc", {{"main", {source}}}, archive)),
          "create the incoming SystemC archive independently of the export under test");
#else
    Check(exported && exported.count == 2 && !fs::exists(local),
          "without the provider, SystemC export retains the historical bank route");
#endif

    Put(preview_bank / "global.json", global);
    Put(preview_bank / "slot-1.json", "preview checkpoint");
    Check(SystemCLegacyWritableRoot(game, preview) == preview_bank.parent_path() &&
          ResolveSaveLocations(request).for_export.at("main").root == preview_bank,
          "an existing SystemC preview bank has priority over the original Godot root");
    fs::remove_all(preview_bank);

    const auto outside = root / "external";
    fs::rename(source, outside);
    fs::create_directory_symlink(outside, source);
    Check(SystemCLegacyWritableRoot(game, preview) != source.parent_path() &&
          ExportGameSaveArchive("SystemC", request, root / "linked.zip").error != "",
          "SystemC rejects a linked Godot bank before launch and export");
    fs::remove(source);
    fs::rename(outside, source);
    fs::rename(source / "global.json", root / "outside-global.json");
    fs::create_symlink(root / "outside-global.json", source / "global.json");
    Check(SystemCLegacyWritableRoot(game, preview) != source.parent_path() &&
          ExportGameSaveArchive("SystemC", request, root / "linked-global.zip").error != "",
          "SystemC rejects a Godot bank with a linked global file");
    fs::remove(source / "global.json");
    fs::rename(root / "outside-global.json", source / "global.json");

    Put(source / "slot-1.json", R"({"checkpoint":"later"})");
    const auto backup = root / "previous.zip";
    Check(static_cast<bool>(RestoreGameSaveArchive("SystemC", request, archive, backup)) &&
          Read(local / "slot-1.json") == R"({"checkpoint":"old"})" &&
          Read(source / "slot-1.json") == R"({"checkpoint":"later"})" && Read(source / "global.json") == global,
          "first SystemC restore installs local progress and preserves the Godot originals");
    const auto snapshot = root / "snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("SystemC", "systemc", {{"main", {snapshot}}},
                                               backup, root / "unused.zip")) &&
          Read(snapshot / "slot-1.json") == R"({"checkpoint":"later"})",
          "first SystemC restore backs up the original progress before replacement");
    fs::remove(local / "slot-1.json");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          ResolveSaveLocations(request).for_restore.at("main").root == local,
          "a SystemC local global remains authoritative after slots are cleared");

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto library = root / "Documents/Games";
    SaveLocationRequest moved{library / "SystemC Moved", preview, "systemc"};
    moved.managed_library = library;
    moved.prior_game_root = "/private/var/mobile/Containers/Data/Application/"
                            "11111111-1111-4111-8111-111111111111/Documents/Games/SystemC Moved";
    // Godot uses the original absolute path, including the previous container UUID.
    const auto prior_bank = godot / "systemc_games/2cb61224b4b00760f20ea3b7/systemc";
    Put(prior_bank / "global.json", global);
    Put(prior_bank / "slot-1.json", "old container checkpoint");
    fs::create_directories(moved.game_root);
    Check(SystemCLegacyWritableRoot(moved) == prior_bank.parent_path() &&
          ResolveSaveLocations(moved).for_export.at("main").root == prior_bank,
          "a moved iOS SystemC card locates its original UUID bank for launch and export");
    moved.game_root = library / "Different SystemC";
    fs::create_directories(moved.game_root);
    Check(SystemCLegacyWritableRoot(moved) != prior_bank.parent_path() &&
          ResolveSaveLocations(moved).for_export.at("main").root != prior_bank,
          "a prior iOS SystemC card path cannot import a different managed game's bank");
#endif
}

void ExerciseAppleMagesSaves() {
    const Fixture fixture;
    const auto support = fixture.root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = fixture.root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto source = godot / "saves/mo8";
    const auto preview_bank = preview / "saves/mo8";
    const auto game = fixture.root / "Game";
    const auto writable = game / "savedata/mages";
    const auto local = writable / "saves/mo8";
    const SaveLocationRequest request{game, preview, "mages"};
    Put(game / "script.mpk", "script");
    Put(game / "system.mpk", "system");
    Put(game / "bg1.mpk", "background");
    Put(godot / "saves/mo6tw/another.sav", "another profile");
    Put(godot / "basepaths.lua", "generated configuration");
    Check(ResolveSaveLocations(request).migration_sources.at("main") == preview_bank,
          "a different Godot MAGES profile cannot seed this game");

    Put(source / "nested/slot.dat", "first checkpoint");
    const auto archive = fixture.root / "checkpoint.zip";
    const auto exported = ExportGameSaveArchive("Game", request, archive);
    Check(static_cast<bool>(exported) && exported.count == 1 && !fs::exists(local),
          "MAGES pre-launch export finds only the selected Godot profile");

    Put(source / "nested/slot.dat", "later checkpoint");
    Put(source / "second.dat", "unmentioned save");
    const auto backup = fixture.root / "previous.zip";
    Check(static_cast<bool>(RestoreGameSaveArchive("Game", request, archive, backup)) &&
          Read(local / "nested/slot.dat") == "first checkpoint" &&
          Read(local / "second.dat") == "unmentioned save", "restore the profile before first MAGES launch");
    const auto snapshot = fixture.root / "snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("Game", "mages", {{"main", {snapshot}}}, backup, fixture.root / "unused.zip")) &&
          Read(snapshot / "nested/slot.dat") == "later checkpoint" && Read(snapshot / "second.dat") == "unmentioned save",
          "MAGES pre-restore backup includes the original profile contents");

    const auto launch = fixture.root / "new installation";
    Put(launch / "Mo8/script.mpk", "script");
    fs::create_symlink(godot / "saves/mo6tw/another.sav", source / "foreign.sav");
    const auto started = PrepareMagesWritableRoot(launch, preview);
    Check(started == launch / "savedata/mages" && Read(started / "saves/mo8/nested/slot.dat") == "later checkpoint" &&
          !fs::exists(started / "saves/mo6tw") && !fs::exists(started / "basepaths.lua") &&
          !fs::exists(started / "saves/mo8/foreign.sav") &&
          Read(source / "nested/slot.dat") == "later checkpoint", "first MAGES launch migrates only the matching profile");

    fs::create_directories(preview_bank);
    const auto another = fixture.root / "another installation";
    Put(another / "Mo8/script.mpk", "script");
    const SaveLocationRequest second{another, preview, "mages"};
    Check(ResolveSaveLocations(second).for_export.at("main").root == preview_bank &&
          ExportGameSaveArchive("Game", second, fixture.root / "empty.zip").error == "no_saves",
          "even an empty standalone preview profile takes precedence over Godot");
    Put(preview_bank / "slot.dat", "preview checkpoint");
    Check(Read(PrepareMagesWritableRoot(another, preview) / "saves/mo8/slot.dat") == "preview checkpoint",
          "MAGES starts with the standalone preview profile when it exists");
    fs::remove_all(local / "nested");
    fs::remove(local / "second.dat");
    Check(PrepareMagesWritableRoot(game, preview) == writable && fs::exists(local / ".aether-local-bank-v1") &&
          ExportGameSaveArchive("Game", request, fixture.root / "cleared.zip").error == "no_saves",
          "MAGES preserves deliberately cleared local slots after migration");

    fs::remove_all(preview_bank);
    fs::rename(source, godot / "original");
    fs::create_directory_symlink(godot / "original", source);
    Check(ResolveSaveLocations(request).migration_sources.at("main") == preview_bank,
          "ignore a linked MAGES profile in the Godot store");
    fs::remove(source);
    fs::rename(godot / "saves", godot / "original-saves");
    fs::create_directory_symlink(godot / "original-saves", godot / "saves");
    Put(godot / "original-saves/mo8/slot.dat", "must not migrate");
    Check(ResolveSaveLocations(request).migration_sources.at("main") == preview_bank,
          "ignore an old MAGES profile reached through a linked saves directory");
    fs::create_directory_symlink(godot / "original", preview_bank);
    Check(ResolveSaveLocations(second).restore_error == "unsafe_path",
          "an unsafe preview profile prevents MAGES migration through its link");
}

void ExerciseAppleWa2Flags() {
    const Fixture fixture;
    const auto support = fixture.root / "Library/Application Support";
    const auto preview = support / "Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto godot = fixture.root / "Documents";
#else
    const auto godot = support / "Godot/app_userdata/AetherKiri";
#endif
    const auto source = godot / "wa2";
    const auto game = fixture.root / "game";
    const auto local = game / "savedata/wa2";
    const SaveLocationRequest request{game, preview, "wa2"};
    fs::create_directories(game);
    fs::create_directories(preview / "wa2");
    Put(source / "sysflags.bin", "old WA2 system flags");
    Put(source / "asset.bin", "unrelated");
    const auto archive = fixture.root / "flags.zip";
    const auto exported = ExportGameSaveArchive("WA2", request, archive);
    Check(static_cast<bool>(exported) && exported.count == 1 && !fs::exists(local),
          "export only the original Godot flags before first launch");

    const auto restored_game = fixture.root / "restored";
    fs::create_directory(restored_game);
    const SaveLocationRequest restored{restored_game, preview, "wa2"};
    Put(source / "sysflags.bin", "later Godot flags");
    const auto backup = fixture.root / "previous.zip";
    Check(static_cast<bool>(RestoreGameSaveArchive("WA2", restored, archive, backup)) &&
          Read(restored_game / "savedata/wa2/sysflags.bin") == "old WA2 system flags",
          "restore the exported flags into the selected game");
    const auto snapshot = fixture.root / "snapshot";
    Check(static_cast<bool>(RestoreSaveArchive("WA2", "wa2", {{"flags", {snapshot}}}, backup,
                                               fixture.root / "unused.zip")) &&
          Read(snapshot / "sysflags.bin") == "later Godot flags",
          "back up the committed original flags when restoring before first launch");

    Check(PrepareWa2SystemFlags(game, preview) == local && Read(local / "sysflags.bin") == "later Godot flags" &&
          !fs::exists(local / "asset.bin") && Read(source / "sysflags.bin") == "later Godot flags",
          "first launch copies the original Godot flags and preserves the source");
    Put(preview / "wa2/sysflags.bin", "preview flags");
    const auto second = fixture.root / "second";
    fs::create_directory(second);
    Check(Read(PrepareWa2SystemFlags(second, preview) / "sysflags.bin") == "preview flags",
          "prefer committed preview flags when both application stores have a copy");
    fs::remove(local / "sysflags.bin");
    Check(PrepareWa2SystemFlags(game, preview) == local && !fs::exists(local / "sysflags.bin") &&
          ExportGameSaveArchive("WA2", request, fixture.root / "cleared.zip").error == "no_saves",
          "the local migration marker preserves explicitly cleared flags across launch and export");

    fs::remove(preview / "wa2/sysflags.bin");
    fs::remove(source / "sysflags.bin");
    const auto outside = fixture.root / "unrelated/sysflags.bin";
    Put(outside, "private");
    fs::create_symlink(outside, source / "sysflags.bin");
    Check(ResolveSaveLocations(restored).migration_sources.at("flags") == preview / "wa2",
          "ignore a link in place of the original flags");
    fs::remove(source / "sysflags.bin");
    fs::rename(source, godot / "old");
    fs::create_directory_symlink(outside.parent_path(), source);
    Check(ResolveSaveLocations(restored).migration_sources.at("flags") == preview / "wa2",
          "ignore a link in place of the original Godot flags directory");
}
#endif

void ExerciseMinoriLegacyRecovery() {
    const Fixture fixture;
    const auto game = fixture.root / "Minori game";
    const auto entry = game / "game.exe";
    const auto old = fixture.root / "old app data";
    const auto bank = game / "savedata/minori";
    constexpr char slot_bytes[] = "MINORISV\0\x80named slot";
    const std::string slot(slot_bytes, sizeof(slot_bytes) - 1);
    Put(entry, "fixture");
    Put(old / "system.dat", "global progress");
    Put(old / "save/slot-01.sav", "MINORIS");
    Put(old / "save/slot-00.sav", slot);
    Put(old / "save/slot-11.sav", slot);
    Put(old / "save/unrelated.dat", slot);
    const auto recover = [](const fs::path &game_path, const fs::path &source) {
        char *result = aether_recover_minori_legacy_saves(game_path.c_str(), source.c_str());
        Check(result != nullptr, "Minori recovery returned a result");
        const auto json = nlohmann::json::parse(result);
        aether_save_exchange_free(result);
        return json;
    };
    const auto failed = [](const auto &answer, const char *error) {
        return answer.at("error") == error && answer.at("count") == 0;
    };
    Check(failed(recover(entry, old), "no_saves") && !fs::exists(bank),
          "Minori requires a recognizable slot before copying shared globals");
    Put(old / "save/slot-01.sav", slot);
    Put(old / "save/slot-10.sav", "MINORISVlast");
    fs::create_symlink(old / "save/slot-01.sav", old / "save/slot-02.sav");
    fs::create_directories(bank);
    const auto result = recover(entry, old);
    Check(result.at("error") == "" && result.at("count") == 3 &&
          Read(bank / "save/slot-01.sav") == slot && Read(bank / "save/slot-10.sav") == "MINORISVlast" &&
          Read(bank / "system.dat") == "global progress" && fs::exists(bank / ".aether-local-bank-v1") &&
          std::distance(fs::directory_iterator(bank / "save"), fs::directory_iterator{}) == 2 &&
          Read(old / "save/slot-01.sav") == slot && Read(old / "system.dat") == "global progress",
          "recover only recognized Minori slots and optional globals from a selected old data folder");
    Put(bank / "save/slot-01.sav", "new progress");
    Check(failed(recover(game, old), "target_not_empty") && Read(bank / "save/slot-01.sav") == "new progress",
          "repeated Minori recovery leaves existing progress intact");

    const auto second = fixture.root / "second";
    fs::create_directory(second);
    fs::remove(old / "system.dat");
    fs::create_symlink(entry, old / "system.dat");
    auto one = std::async(std::launch::async, [&] { return recover(second, old); });
    auto two = recover(second, old);
    const auto first = one.get();
    const auto &success = first.at("error") == "" ? first : two;
    const auto &other = first.at("error") == "" ? two : first;
    Check(success.at("error") == "" && success.at("count") == 2 && failed(other, "target_not_empty") &&
          !fs::exists(second / "savedata/minori/system.dat") &&
          Read(second / "savedata/minori/save/slot-01.sav") == slot &&
          std::distance(fs::directory_iterator(second / "savedata"), fs::directory_iterator{}) == 1,
          "one concurrent Minori recovery succeeds and excludes linked globals");

    const auto third = fixture.root / "third";
    fs::create_directory(third);
    fs::create_directory_symlink(old, third / "savedata");
    Check(failed(recover(third, old), "unsafe_path") && !fs::exists(old / "minori"),
          "reject a linked target parent");
    fs::remove(third / "savedata");
    fs::create_directory(third / "savedata");
    fs::create_directory_symlink(old, third / "savedata/minori");
    Check(failed(recover(third, old), "unsafe_path"), "reject a linked target bank");
    fs::remove(third / "savedata/minori");
    fs::create_directory_symlink(old, fixture.root / "link");
    Check(failed(recover(third, fixture.root / "link"), "unsafe_path"), "reject a linked legacy root");
    const auto linked_slots = fixture.root / "linked slots";
    fs::create_directory(linked_slots);
    fs::create_directory_symlink(old / "save", linked_slots / "save");
    Check(failed(recover(third, linked_slots), "unsafe_path"), "reject a linked source slot directory");
}

void ExerciseAliceSaveRecovery(const std::string &runtime, const char *script, const char *key, const char *slot) {
    const Fixture fixture;
    const auto root = fs::canonical(fixture.root);
    const auto game = root / "Games/Story";
    const auto support = root / "Library/Application Support";
    const auto user = support / "Aether ONS Preview";
    const auto relative = fs::path(runtime) / key;
    const auto writable = game / "savedata";
    const auto local = writable / relative;
    const auto preview = user / relative;
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto original = root / "Documents" / relative;
#elif defined(__APPLE__)
    const auto original = support / "Godot/app_userdata/AetherKiri" / relative;
#else
    const auto original = preview;
#endif
    const SaveLocationRequest request{game, user, runtime};
    Put(game / script, "scenario");
    Put(game / "scenario.txt", "unrelated to the script fingerprint");
    fs::create_directories(local);
    Put(original.parent_path() / "different-id" / slot, "other game");
    Check(!ExportGameSaveArchive("Story", request, root / "other.zip"), "ignore another AliceSoft title");
    fs::create_directory_symlink(original.parent_path() / "different-id", original);
    Check(!ExportGameSaveArchive("Story", request, root / "linked.zip"), "ignore a linked AliceSoft bank");
    fs::remove(original);

    Put(original / slot, "original checkpoint");
    Put(original / "cache/image", "excluded");
    Put(original / "font-faces/font", "excluded");
    Put(original / "extra/cache/state", "game state");
    Put(original / "extra/font-faces/state", "game state");
    if (original != preview) {
        Put(preview / "cache/image", "unused cache");
        Put(preview / "font-faces/font", "unused font");
        Put(preview / ".aether-save-stage-old" / slot, "unfinished");
        Put(preview / ".aether-local-bank-v1", "old marker");
        fs::create_symlink(original / slot, preview / "linked-slot");
    }
    const auto archive = root / "original.zip";
    const auto exported = ExportGameSaveArchive("Story", request, archive);
    const auto snapshot = root / "export";
    Check(exported && exported.count == 3 && fs::is_empty(local) &&
          RestoreSaveArchive("Story", runtime, {{"main", {snapshot}}}, archive, root / "unused.zip") &&
          Read(snapshot / slot) == "original checkpoint" && Read(snapshot / "extra/cache/state") == "game state" &&
          Read(snapshot / "extra/font-faces/state") == "game state" && !fs::exists(snapshot / "cache") &&
          !fs::exists(snapshot / "font-faces"), "prelaunch AliceSoft export finds the original bank behind an empty local bank");

    Put(original / slot, "newer original");
    const auto backup = root / "previous.zip";
    const auto restored = RestoreGameSaveArchive("Story", request, archive, backup);
    const auto previous = root / "previous";
    Check(restored && restored.backed_up &&
          RestoreSaveArchive("Story", runtime, {{"main", {previous}}}, backup, root / "unused-backup.zip") &&
          Read(previous / slot) == "newer original" && Read(local / slot) == "original checkpoint" &&
          Read(original / slot) == "newer original", "first AliceSoft restore backs up previous progress and preserves its source");

    fs::remove_all(local);
    fs::create_symlink(original.parent_path() / "different-id" / slot, original / "linked-slot");
    Put(root / "portable/unrelated.sav", "incoming");
    const auto overlay = root / "additional.zip";
    Check(static_cast<bool>(ExportSaveArchive("Story", runtime, {{"main", {root / "portable"}}}, overlay)),
          "build an archive that leaves the existing AliceSoft slot intact");
    Check(RestoreGameSaveArchive("Story", request, overlay, root / "before-additional.zip") &&
          Read(local / slot) == "newer original" &&
          !fs::exists(local / "linked-slot") && !fs::exists(local / "cache") && !fs::exists(local / "font-faces") &&
          Read(local / "extra/cache/state") == "game state" && Read(local / "extra/font-faces/state") == "game state" &&
          fs::is_regular_file(local / ".aether-local-bank-v1"), "AliceSoft recovery publishes the original bank under its exact script ID");
    fs::remove(original / "linked-slot");
    if (original != preview) {
        fs::remove_all(preview);
        Put(preview / slot, "newer preview");
    }
    Put(local / slot, "local progress");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          RestoreGameSaveArchive("Story", request, overlay, root / "before-local.zip") &&
          Read(local / slot) == "local progress",
          "existing local AliceSoft progress wins over Preview and the original");
    fs::remove(local / slot);
    fs::remove(local / "unrelated.sav");
    fs::remove_all(local / "extra");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          !ExportGameSaveArchive("Story", request, root / "cleared.zip"),
          "the AliceSoft local marker preserves an intentional clear");

    fs::remove_all(local);
    fs::create_directories(local / "existing-empty-directory");
    Check(ResolveSaveLocations(request).for_export.at("main").root == local &&
          !ExportGameSaveArchive("Story", request, root / "occupied.zip"),
          "even an empty nested directory makes the AliceSoft local bank authoritative");
    fs::remove_all(local);
    Put(preview / slot, "newer preview");
    Check(ResolveSaveLocations(request).for_export.at("main").root == preview &&
          RestoreGameSaveArchive("Story", request, overlay, root / "before-preview.zip") &&
          Read(local / slot) == "newer preview" &&
          Read(preview / slot) == "newer preview",
          "an established Preview bank supplies AliceSoft export and restore ahead of the Apple original");
    if (original != preview) Check(Read(original / slot) == "newer original", "the Apple original remains untouched");
}

void ExerciseSystem4KeepBothIdentity() {
    const Fixture fixture;
    const auto game = fs::canonical(fixture.root) / "Games/Story";
    const SaveLocationRequest request{game, fixture.root / "user", "xsystem4"};
    const auto script = game / "Story.AIN";
    const auto alias = game / "Story (2).ain";
    const auto prefix = std::string(65536, '\0');
    Put(script, prefix + "original tail");
    const auto bank = ResolveSaveLocations(request).for_restore.at("main").root;
    Put(bank / "checkpoint.asd", "existing checkpoint");

    Put(alias, prefix + "original tail");
    Put(game / "Story (10000).AIN", prefix + "original tail");
    const auto matching = ResolveSaveLocations(request);
    Check(matching.for_restore.at("main").root == bank && matching.for_export.at("main").root == bank,
          "byte-identical Keep both aliases preserve the original System 4 save bank");
    const auto archive = fixture.root / "checkpoint.zip";
    Check(static_cast<bool>(ExportGameSaveArchive("Story", request, archive)),
          "export the original System 4 checkpoint with numbered copies present");
    const auto restored = fixture.root / "verified";
    Check(RestoreSaveArchive("Story", "xsystem4", {{"main", {restored}}}, archive, fixture.root / "unused.zip") &&
          Read(restored / "checkpoint.asd") == "existing checkpoint", "unchanged System 4 checkpoint bytes");

    fs::remove(game / "Story (10000).AIN");
    Put(alias, prefix + "modified tail");
    const auto different = ResolveSaveLocations(request).for_restore.at("main").root;
    Check(different != bank, "compare beyond the legacy 64 KiB fingerprint before dropping an alias");
    Check(!ExportGameSaveArchive("Story", request, fixture.root / "wrong-bank.zip"),
          "genuinely distinct numbered script cannot export the original checkpoint");

    fs::remove(alias);
    Put(game / "Story (10001).AIN", prefix + "original tail");
    Check(ResolveSaveLocations(request).for_restore.at("main").root != bank,
          "files outside the Keep both suffix range still contribute their script name");
    fs::remove(game / "Story (10001).AIN");
    fs::create_symlink(script, alias);
    Check(ResolveSaveLocations(request).for_restore.at("main").root == bank,
          "save archive continues excluding symbolic links");

    fs::remove(alias);
    Put(alias, prefix + "original tail");
    Put(different / "checkpoint.asd", "older alias checkpoint");
    Check(ResolveSaveLocations(request).for_export.at("main").root == bank &&
          Read(different / "checkpoint.asd") == "older alias checkpoint",
          "a populated canonical bank wins without touching the old bank");
    fs::remove(bank / "checkpoint.asd");
    Put(bank / ".aether-local-bank-v1", "");
    Check(ResolveSaveLocations(request).for_export.at("main").root == bank &&
          !ExportGameSaveArchive("Story", request, fixture.root / "cleared.zip"),
          "an intentional canonical clear cannot revive old alias progress");
    fs::remove(bank / ".aether-local-bank-v1");

    const auto previous = ResolveSaveLocations(request);
    Check(previous.for_export.at("main").root == different && previous.for_restore.at("main").root == different,
          "an existing pre-fix local bank stays active when canonical is empty");
    const auto previous_archive = fixture.root / "previous-alias.zip";
    const auto previous_snapshot = fixture.root / "verified-previous";
    Check(ExportGameSaveArchive("Story", request, previous_archive) &&
          RestoreSaveArchive("Story", "xsystem4", {{"main", {previous_snapshot}}}, previous_archive,
                             fixture.root / "unused-previous.zip") &&
          Read(previous_snapshot / "checkpoint.asd") == "older alias checkpoint",
          "export keeps previously written alias checkpoint bytes");

    fs::remove_all(different);
    const auto old_app = request.user_root / "xsystem4" / different.filename();
    Put(old_app / "checkpoint.asd", "older app checkpoint");
    const auto pending = ResolveSaveLocations(request);
    Check(pending.for_export.at("main").root == old_app && pending.for_restore.at("main").root == bank &&
          pending.migration_sources.at("main") == old_app, "previous app data can seed the canonical bank");
    const auto canonical_app = request.user_root / "xsystem4" / bank.filename();
    Put(canonical_app / "checkpoint.asd", "canonical app checkpoint");
    Check(ResolveSaveLocations(request).for_export.at("main").root == canonical_app &&
          Read(old_app / "checkpoint.asd") == "older app checkpoint",
          "canonical app progress wins without disturbing older app progress");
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
    const auto legacy = user / "system3/c385dc3a29cedd43";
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
    const auto tyrano_local = tyrano / "savedata/tyranoscript";
    fs::create_directories(tyrano_local);
    const auto tyrano_prelaunch = fixture.root / "tyrano-prelaunch.zip";
    const auto tyrano_exported = fixture.root / "tyrano-exported";
    Check(static_cast<bool>(ExportGameSaveArchive("Tyrano", tyrano_request, tyrano_prelaunch)) &&
          static_cast<bool>(RestoreSaveArchive("Tyrano", "tyranoscript", {{"main", {tyrano_exported}}},
                                               tyrano_prelaunch, fixture.root / "unused-prelaunch.zip")) &&
          Read(tyrano_exported / "local_storage.json") == "last committed revision" && fs::is_empty(tyrano_local),
          "prelaunch Tyrano export reads the committed legacy backup with an empty local bank");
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

void ExerciseNexasSaveLocations() {
    Fixture f;
    const auto game = f.root / "games" / "NeXAS";
    const auto other = f.root / "more" / "NeXAS";
    fs::create_directories(game);
    fs::create_directories(other);
    const auto user = f.root / "profile";
    const SaveLocationRequest request{game, user, "nexas"}, second{other, user, "nexas"};
    const auto bank = ResolveSaveLocations(request).for_restore.at("main").root;
    const auto foreign = ResolveSaveLocations(second).for_restore.at("main").root;
    const auto id = bank.parent_path().filename().string();
    Check(bank == user / "nexas_games" / id / "nexas" && id.size() == 16 && bank != foreign &&
          !fs::exists(user), "NeXAS preview must select a distinct canonical game bank without writes");
    Put(game / "savedata" / "unrelated.txt", "not provider data");
    const auto archive = f.root / "game.zip", backup = f.root / "backup.zip";
    Check(ExportGameSaveArchive("Game", request, archive).error == "no_saves", "ignore unrelated game savedata");
    const auto flat = user / "nexas", marker = flat / "LegacyOwner.txt";
    Put(flat / "save001.nxs", "old game");
    Check(!ResolveSaveLocations(request).restore_error.empty() &&
          !ExportGameSaveArchive("Game", request, archive) && !fs::exists(marker),
          "unbound NeXAS saves must not be attributed by a ZIP preview");
    Put(marker, id + "\n");
    Put(flat / "GlobalProfile.dat", "settings");
    fs::create_directories(flat / "retail-protected/save001");
    Check(ResolveSaveLocations(request).for_export.at("main").root == flat &&
          ResolveSaveLocations(second).for_restore.at("main").root == foreign, "only the matching owner uses the flat bank");
    const auto exported = ExportGameSaveArchive("Game", request, archive);
    Check(exported && exported.count == 3, "NeXAS exports slots, protection and profile without its owner");
    Put(foreign / "save001.nxs", "before");
    const auto restore = RestoreGameSaveArchive("Game", second, archive, backup);
    Check(restore && restore.backed_up && Read(foreign / "save001.nxs") == "old game" &&
          fs::is_directory(foreign / "retail-protected/save001") && Read(foreign / "GlobalProfile.dat") == "settings" && !fs::exists(foreign / "LegacyOwner.txt") &&
          Read(marker) == id + "\n", "restore NeXAS to another selected copy without claiming its neighbor");
    const auto restore_again = RestoreGameSaveArchive("Game", second, archive, f.root / "already-protected.zip");
    Check(restore_again && fs::is_empty(foreign / "retail-protected/save001"),
          "restoring an already protected slot preserves its empty directory");
    Put(foreign / "retail-protected/save001/unexpected", "keep");
    Check(!ExportGameSaveArchive("Game", second, f.root / "unexpected.zip") &&
          !RestoreGameSaveArchive("Game", second, archive, f.root / "unexpected-backup.zip") &&
          Read(foreign / "retail-protected/save001/unexpected") == "keep",
          "a malformed protection directory cannot be silently truncated");
    const auto reserved = f.root / "reserved";
    Put(reserved / "LEGACYOWNER.TXT", "foreign");
    Check(bool(ExportSaveArchive("Game", "nexas", {{"main", {reserved}}}, f.root / "owner.zip")),
          "create an independent ZIP with an ownership marker");
    Check(!RestoreGameSaveArchive("Game", request, f.root / "owner.zip", f.root / "invalid-backup.zip") &&
          Read(marker) == id + "\n" && !fs::exists(f.root / "invalid-backup.zip"), "ZIP cannot replace owner aliases");
#if defined(__APPLE__)
    const auto apple_user = f.root / "Library/Application Support/Aether ONS Preview";
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto original = f.root / "Documents";
#else
    const auto original = apple_user.parent_path() / "Godot/app_userdata/AetherKiri";
#endif
    const SaveLocationRequest apple{game, apple_user, "nexas"};
    Put(original / "nexas/LegacyOwner.txt", id + "\n");
    Put(original / "nexas/Save/save.dat", "old Godot slot");
    const auto current = apple_user / "nexas_games" / id / "nexas";
    Check(ResolveSaveLocations(apple).for_export.at("main").root == original / "nexas" &&
          bool(ExportGameSaveArchive("Game", apple, f.root / "old-godot.zip")) && !fs::exists(current),
          "preview and export identified NeXAS Godot saves before play without migrating them");
    Check(PrepareNexasWritableRoot(apple) == apple_user && Read(current / "Save/save.dat") == "old Godot slot" &&
          !fs::exists(current / "LegacyOwner.txt") && Read(original / "nexas/LegacyOwner.txt") == id + "\n",
          "playback seeds a scoped NeXAS bank without copying or changing legacy ownership");
    fs::remove_all(current);
    fs::create_directories(current);
    Check(ExportGameSaveArchive("Game", apple, f.root / "cleared.zip").error == "no_saves" &&
          PrepareNexasWritableRoot(apple) == apple_user && fs::is_empty(current), "a cleared scoped bank stays cleared");
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
    const auto library = original / "Games";
    SaveLocationRequest moved{library / "Collection/NeXAS", apple_user, "nexas"};
    moved.managed_library = library;
    moved.prior_game_root = "/var/mobile/Containers/Data/Application/"
                            "12345678-1234-4abc-8def-123456789abc/Documents/Games/Collection/NeXAS";
    fs::create_directories(moved.game_root);
    const auto old_key = fs::path("nexas_games/106033ef71020960/nexas");
    Put(original / old_key / "save002.nxs", "old container");
    const auto target = ResolveSaveLocations(moved).for_restore.at("main").root;
    auto unrelated = moved;
    unrelated.game_root = library / "Other/NeXAS";
    fs::create_directories(unrelated.game_root);
    Check(ResolveSaveLocations(unrelated).migration_sources.empty(), "a different managed card cannot borrow an old NeXAS bank");
    Put(apple_user / old_key / "save002.nxs", "other history");
    Check(ResolveSaveLocations(moved).export_error == "ambiguous_save_location" && !fs::exists(target),
          "competing historical NeXAS banks cannot be merged by preview");
    fs::remove_all(apple_user / old_key);
    Check(ResolveSaveLocations(moved).for_export.at("main").root == original / old_key && !fs::exists(target) &&
          PrepareNexasWritableRoot(moved) == apple_user && Read(target / "save002.nxs") == "old container",
          "a validated previous iOS card locates and copies its own NeXAS bank at first play");
#endif
#endif
}

void ExerciseTyranoLocalAtomicFile() {
    const Fixture fixture;
    const auto root = fixture.root;
    const auto game = root / "game";
    const auto user = root / "files";
    const auto local = game / "savedata/tyranoscript";
    const auto storage = local / "local_storage.json";
    const auto committed = local / "local_storage.json.bak";
    const auto pending = local / "local_storage.json.new";
    const auto content = root / "incoming";
    const auto input = root / "incoming.zip";
    const auto snapshot = root / "snapshot";
    const SaveLocationRequest request{game, user, "tyranoscript"};
    constexpr auto new_progress = R"({"slot":"restored"})";
    constexpr auto old_progress = R"({"slot":"committed"})";
    constexpr auto old_base = R"({"slot":"uncommitted"})";
    constexpr auto draft = R"({"slot":"pending"})";
    Put(content / "local_storage.json", new_progress);
    Check(static_cast<bool>(ExportSaveArchive("Tyrano", "tyranoscript", {{"main", {content}}}, input)),
          "build a portable Tyrano restore fixture");
    Put(storage, old_base);
    Put(committed, old_progress);
    Put(pending, draft);
    Put(local / ".aether-local-bank-v1", "marker");
    const auto legacy = ResolveSaveLocations(request).migration_sources.at("main");
    Put(legacy / "local_storage.json", "old application bank");

    const auto extract = [&](const fs::path &archive, const std::string &label) {
        const auto target = snapshot / label;
        const auto unpacked = RestoreSaveArchive("Tyrano", "tyranoscript", {{"main", {target}}}, archive,
                                                 root / ("unused-" + label + ".zip"));
        Check(unpacked && unpacked.count == 1 && !fs::exists(target / "local_storage.json.bak") &&
              !fs::exists(target / "local_storage.json.new"), "archive contains only the canonical Tyrano save");
        return Read(target / "local_storage.json");
    };
    const auto output = root / "export.zip";
    Check(ExportGameSaveArchive("Tyrano", request, output).count == 1 &&
          extract(output, "export") == old_progress &&
          Read(storage) == old_base && Read(committed) == old_progress && Read(pending) == draft,
          "Tyrano exports the committed local backup without touching either pending file");

    const auto backup = root / "backup.zip";
    const auto malformed = root / "malformed.zip";
    Put(malformed, "truncated archive");
    Check(RestoreGameSaveArchive("Another game", request, input, backup).error == "different_game" &&
          RestoreGameSaveArchive("Tyrano", request, malformed, backup).error == "invalid_archive" &&
          !fs::exists(backup) && Read(storage) == old_base && Read(committed) == old_progress && Read(pending) == draft,
          "a wrong-game or malformed ZIP cannot alter the local AtomicFile state");

    fs::remove(storage);
    const auto only_backup = root / "only-backup.zip";
    Check(ExportGameSaveArchive("Tyrano", request, only_backup).count == 1 &&
          extract(only_backup, "only-backup") == old_progress,
          "a local AtomicFile backup can be the only committed save");
    const auto restored = RestoreGameSaveArchive("Tyrano", request, input, backup);
    Check(restored && restored.backed_up && extract(backup, "backup") == old_progress &&
          Read(storage) == new_progress && !fs::exists(committed) && !fs::exists(pending) &&
          Read(local / ".aether-local-bank-v1") == "marker" &&
          Read(legacy / "local_storage.json") == "old application bank",
          "Tyrano restores canonical storage and backs up the previous committed value");

    Put(storage, old_base);
    Put(pending, draft);
    Put(committed / "keep", "blocked sidecar");
    const auto blocked_backup = root / "blocked-backup.zip";
    const auto blocked = RestoreGameSaveArchive("Tyrano", request, input, blocked_backup);
    Check(blocked.error == "unsafe_path" && Read(storage) == old_base && Read(pending) == draft &&
          Read(committed / "keep") == "blocked sidecar" && !fs::exists(blocked_backup),
          "a non-file sidecar is rejected before backup or restore");
    fs::remove_all(committed);

#if defined(__APPLE__)
    Put(committed, old_progress);
    const auto failed_path = root / "rollback-backup.zip";
    Check(chflags(committed.c_str(), UF_IMMUTABLE) == 0, "make the committed sidecar immutable for rollback");
    const auto failed = RestoreGameSaveArchive("Tyrano", request, input, failed_path);
    Check(chflags(committed.c_str(), 0) == 0, "clear the fixture's immutable flag");
    Check(failed.error == "write_failed" && failed.backed_up && extract(failed_path, "rollback") == old_progress &&
          Read(storage) == old_base && Read(pending) == draft && Read(committed) == old_progress,
          "a failed final sidecar retirement rolls back the primary file and unfinished write");
    fs::remove(committed);
#endif

    fs::remove(storage);
    Check(ExportGameSaveArchive("Tyrano", request, root / "pending-only.zip").error == "no_saves",
          "an uncommitted local write cannot be exported or revive a legacy checkpoint");
    const auto empty_backup = root / "pending-only-backup.zip";
    const auto committed_restore = RestoreGameSaveArchive("Tyrano", request, input, empty_backup);
    Check(committed_restore && !committed_restore.backed_up && !fs::exists(empty_backup) &&
          !fs::exists(pending) && Read(storage) == new_progress,
          "restoring over empty local progress discards only the unfinished write");

    const auto unrestricted = root / "unrestricted";
    Put(unrestricted / "local_storage.json.bak", old_progress);
    Put(unrestricted / "local_storage.json.new", draft);
    Check(RestoreSaveArchive("Tyrano", "tyranoscript", {{"main", {unrestricted}}}, input,
                             root / "unrestricted-backup.zip") &&
          Read(unrestricted / "local_storage.json.bak") == old_progress &&
          Read(unrestricted / "local_storage.json.new") == draft,
          "an unrestricted caller can continue to restore the named files only");
}
} // namespace


int main(int argc, char **argv) {
    using namespace aether::native_host;
    if (argc == 1) {
        try {
            ExerciseMigration();
            ExerciseTyranoLocalAtomicFile();
            ExerciseNexasSaveLocations();
            ExerciseSoftPalArchive();
            ExerciseVisualArtsSaveArchives();
            ExerciseLocalizedSiglusSaveLocations();
            ExerciseRenpyLegacyExport();
            // Godot FNV-1a identities for the eight bytes "scenario" and each lowercased scenario filename.
            ExerciseAliceSaveRecovery("system3", "aDiSk.DaT", "f4685df23f246560", "ASLEEP_A.DAT");
            ExerciseAliceSaveRecovery("xsystem35", "StorySA.ALD", "51b76e87ad845393", "asleep.asd");
            ExerciseAliceSaveRecovery("xsystem4", "Story.AIN", "1dd9679486906216", "checkpoint.asd");
            ExerciseSystem4KeepBothIdentity();
            ExerciseMinoriLegacyRecovery();
            ExerciseRfvpSelectedHcbArchive();
#if defined(__APPLE__)
            ExerciseQlieSaveLocations();
            ExerciseAppleWa2Flags();
            ExerciseAppleMagesSaves();
            ExerciseAppleSystemCSaves();
            ExerciseAppleKaGuYaSaves();
            ExerciseAppleTyranoSaves();
            ExerciseAppleRenpySaves();
#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
            ExerciseIosDedicatedSaveSync();
#endif
            ExerciseAppleMajiroSaves();
            ExerciseAppleOnsSaves();
            ExerciseAppleRfvpSaves();
            ExerciseAppleBgiSaves();
            ExerciseAppleCmvsArchive();
            ExerciseCmvsExport();
#if defined(AETHER_TEST_ADVHD_SAVE_LOCATOR)
            ExerciseAppleAdvhdLegacyLocator();
#endif
#if defined(AETHER_TEST_CMVS_SAVE_LOCATOR)
            ExerciseAppleCmvsLegacyLocator();
#endif
#endif
#if !defined(_WIN32)
            ExerciseCmvsPreviewArchive();
#endif
#if defined(AETHER_TEST_ARTEMIS_SAVES)
            ExerciseArtemis();
            ExerciseArtemisAutomaticSaveSync();
#if defined(__APPLE__)
            ExerciseAppleArtemisSaves();
#endif
#endif
            ExerciseOnsExport();
            ExerciseCatSystem2();
            ExerciseYurisExport();
#if defined(__APPLE__)
            ExerciseAppleYurisScaffolding();
#endif
            ExerciseYuris();
            ExerciseManagedMajiro();
            ExercisePortableMajiro();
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
