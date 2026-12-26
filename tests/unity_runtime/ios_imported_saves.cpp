// clang++ -std=c++17 tests/unity_runtime/ios_imported_saves.cpp -o /tmp/ios-imported-saves
#include "../../bridge/unity_runtime/ios_imported_saves.h"
#include <cassert>
#include <filesystem>
#include <fstream>
#include <string>

namespace fs = std::filesystem;
using namespace aether::ios_saves;

int main() {
    char tmp[] = "/tmp/aether-saves-XXXXXX";
    assert(mkdtemp(tmp));
    auto games = fs::path(tmp) / "Games";
    auto game = games / "nested/game";
    auto saves = game / "savedata";
    fs::path slot = "unity/WindowsInstall/Save/Resolution.dat";
    fs::create_directories((saves / slot).parent_path());
    std::ofstream(saves / slot) << "settings";
    std::ofstream(saves / ".marker") << "keep";
    std::ofstream(saves / "other") << "other engine";
    fs::create_directory(saves / "empty");
    // Like /var on iOS, /tmp is a system symlink on macOS.
    Directory documents(tmp);
    Directory root(documents.fd, "Games");
    Directory parent(root.fd, "nested/game");
    assert(parent.fd >= 0);
    assert(!repair(root.fd, "nested/game")); // Already writable.
    assert(!repair(root.fd, "../other"));
    assert(!repair(root.fd, "/absolute"));
    fs::create_directory_symlink(game, games / "alias");
    assert(Directory(root.fd, "alias/savedata").fd < 0);

    // Exercise the transaction independently of the test runner's uid.
    auto publish = [&]() {
        Directory source(parent.fd, "savedata");
        return publish_copy(parent.fd, "savedata", source.fd);
    };
    fs::create_symlink(saves / "other", saves / "unity/.unexpected");
    assert(!publish());
    assert(fs::is_symlink(saves / "unity/.unexpected"));
    fs::remove(saves / "unity/.unexpected");
    assert(mkfifo((saves / "pipe").c_str(), 0600) == 0);
    assert(!publish());
    fs::remove(saves / "pipe");
    assert(std::distance(fs::directory_iterator(game), fs::directory_iterator()) == 1);
    assert(publish());
    fs::path backup;
    for (const auto &entry : fs::directory_iterator(game)) {
        if (entry.path().filename().string().find(".aether-save-backup-") == 0) backup = entry.path();
    }
    assert(!backup.empty());
    auto read = [](const fs::path &path) {
        std::ifstream file(path);
        return std::string(std::istreambuf_iterator<char>(file), {});
    };
    assert(read(saves / slot) == "settings");
    assert(read(saves / ".marker") == "keep" && read(saves / "other") == "other engine");
    assert(fs::is_directory(saves / "empty"));
    std::ofstream(saves / slot) << "changed";
    assert(read(saves / slot) == "changed" && read(backup / slot) == "settings");
    assert(!repair(root.fd, "nested/game"));
    fs::remove_all(tmp);
}
