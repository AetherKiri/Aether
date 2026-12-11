#include "aether/native_host/save_archive.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <stdexcept>

namespace {
using namespace aether::native_host;
namespace fs = std::filesystem;

void Check(bool condition, const std::string &message) {
    if (!condition) throw std::runtime_error(message);
}

struct Fixture {
    const fs::path root = fs::temp_directory_path() /
        ("aether-native-save-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    Fixture() { Check(fs::create_directory(root), "create temporary fixture"); }
    ~Fixture() {
        std::error_code error;
        fs::remove_all(root, error);
    }

    void Write(const fs::path &relative, std::string_view contents) const {
        const auto path = root / relative;
        fs::create_directories(path.parent_path());
        std::ofstream file(path, std::ios::binary);
        file.write(contents.data(), static_cast<std::streamsize>(contents.size()));
        file.close();
        Check(static_cast<bool>(file), "write fixture file");
    }
};

constexpr auto kTitle = "游戏甲";
constexpr auto kEngine = "catsystem2";

SaveBanks Game(const fs::path &dir) {
    return {{"main", {dir}}};
}

void Exercise() {
    const Fixture fixture;
    const auto game = fixture.root / "game";
    const auto archive = fixture.root / "current.zip";
    fixture.Write("game/slot.aecs2", {"\0\x01\x80\xff\x06", 5});
    const auto localized = fs::u8path(u8"中文/縮略図ゴ.bin");
    fixture.Write(fs::path("game") / localized, "abc");
    fixture.Write("game/cache/foreign", "don't read");
    fixture.Write("game/font-faces/another", "don't read");
    fixture.Write("game/.aether-local-bank-v1", "internal marker");
    fixture.Write("game/slots/.aether-save-stage-old/original", "recovery file");
    fixture.Write("another/secret", "unrelated game");

    const auto saved = ExportSaveArchive("  游戏甲 ", kEngine, Game(game), archive);
    Check(saved && saved.count == 2 && saved.bytes == 8, "export scoped binary and Unicode files: " + saved.error);
    const auto checked = VerifySaveArchive(kTitle, kEngine, Game(game), archive);
    Check(checked && checked.count == 2 && checked.bytes == 8, "validate round trip: " + checked.error);
    Check(VerifySaveArchive("Other", kEngine, Game(game), archive).error == "different_game", "reject other title");
    Check(VerifySaveArchive(kTitle, "bgi", Game(game), archive).error == "different_game", "reject other engine");
    Check(VerifySaveArchive(kTitle, kEngine, {}, archive).error == "invalid_archive", "reject unknown bank");
    Check(ExportSaveArchive(kTitle, kEngine, Game(game), archive).error == "write_failed", "preserve existing output");
    Check(static_cast<bool>(VerifySaveArchive(kTitle, kEngine, Game(game), archive)), "retained output is intact");
    Check(ExportSaveArchive(kTitle, kEngine, Game(fixture.root / "missing"), fixture.root / "empty.zip").error ==
          "no_saves", "report no saves in absent bank");

    const auto link_root = fixture.root / "links";
    fs::create_directory(link_root);
    fs::create_directory_symlink(game, link_root / "related");
    Check(ExportSaveArchive(kTitle, kEngine, Game(link_root), fixture.root / "link.zip").error ==
          "unsafe_path", "reject linked save directories");

    auto selected = Game(game);
    selected["main"].files = {"slot.aecs2"};
    const auto limited = ExportSaveArchive(kTitle, kEngine, selected, fixture.root / "limited.zip");
    Check(limited && limited.count == 1 && limited.bytes == 5, "export root-level named saves only");
    Check(VerifySaveArchive(kTitle, kEngine, selected, archive).error == "unsafe_path", "enforce allowlist on import");
    selected["main"].files.push_back("../another/secret");
    Check(ExportSaveArchive(kTitle, kEngine, selected, fixture.root / "outside.zip").error ==
          "unsafe_path", "reject paths that escape a bank");

    const auto backup = fixture.root / "before.zip";
    const auto target = fixture.root / "restore";
    fixture.Write("restore/slot.aecs2", "newer progress");
    fixture.Write("restore/other-slot", "keep this");
    const auto failed = RestoreSaveArchive("Other", kEngine, Game(target), archive, backup);
    Check(failed.error == "different_game" && !fs::exists(backup), "reject identity without creating a backup");
    const auto restored = RestoreSaveArchive(kTitle, kEngine, Game(target), archive, backup);
    Check(restored && restored.count == 2 && restored.backed_up, "restore matching archive: " + restored.error);
    const auto read = [](const fs::path &path) {
        std::ifstream file(path, std::ios::binary);
        return std::string(std::istreambuf_iterator<char>(file), {});
    };
    Check(read(target / "slot.aecs2") == std::string("\0\x01\x80\xff\x06", 5) &&
          read(target / localized) == "abc" && read(target / "other-slot") == "keep this",
          "restore archived files and leave other slots");
    const auto prior = fixture.root / "verify-backup";
    Check(static_cast<bool>(RestoreSaveArchive(kTitle, kEngine, Game(prior), backup, fixture.root / "unused.zip")),
          "read original saves from backup");
    Check(read(prior / "slot.aecs2") == "newer progress", "backup retains original bytes");
    Check(!fs::exists(fixture.root / "unused.zip"), "do not create an empty backup");

    // The incoming second entry conflicts with an existing directory. The
    // earlier slot replacement must be reverted and the backup retained.
    const auto rollback = fixture.root / "rollback";
    fixture.Write("rollback/slot.aecs2", "before rollback");
    fs::create_directories(rollback / localized);
    const auto rollback_backup = fixture.root / "rollback.zip";
    const auto conflict = RestoreSaveArchive(kTitle, kEngine, Game(rollback), archive, rollback_backup);
    Check(conflict.error == "write_failed" && conflict.backed_up && fs::exists(rollback_backup), "report write conflict");
    Check(read(rollback / "slot.aecs2") == "before rollback", "restore the previous slot after a write failure");
    Check(fs::is_directory(rollback / localized), "keep the conflicting directory");

    const auto truncated = fixture.root / "damaged.zip";
    fs::copy_file(archive, truncated);
    fs::resize_file(truncated, fs::file_size(truncated) - 8);
    Check(VerifySaveArchive(kTitle, kEngine, Game(game), truncated).error == "invalid_archive", "reject truncated ZIP");
}
} // namespace

int main(int argc, const char **argv) {
    try {
        if (argc == 1) {
            Exercise();
            std::cout << "native save archive contract passed\n";
            return 0;
        }
        // The standalone fixture can exchange archives with Godot's test host.
        if (argc != 4 && argc != 5) return 2;
        const auto game = Game(fs::u8path(argv[2]));
        const auto archive = fs::u8path(argv[3]);
        const std::string_view action = argv[1];
        SaveArchiveResult result;
        if (action == "export" && argc == 4) {
            result = ExportSaveArchive(kTitle, kEngine, game, archive);
        } else if (action == "verify" && argc == 4) {
            result = VerifySaveArchive(kTitle, kEngine, game, archive);
        } else if (action == "restore" && argc == 5) {
            result = RestoreSaveArchive(kTitle, kEngine, game, archive, fs::u8path(argv[4]));
        } else {
            return 2;
        }
        if (!result) {
            std::cerr << result.error << '\n';
            return 1;
        }
        std::cout << "files=" << result.count << " bytes=" << result.bytes << '\n';
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
    return 0;
}
