#include "aether/native_host/runtime_cache.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>

namespace {
namespace fs = std::filesystem;

struct Scratch {
    const fs::path path = fs::temp_directory_path() / ("aether-cache-" +
        std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    Scratch() { fs::create_directory(path); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(path, error);
    }
};

void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void Put(const fs::path &path, const char *value) {
    fs::create_directories(path.parent_path());
    std::ofstream file(path, std::ios::binary);
    Require(bool(file << value), "Could not write fixture.");
}
} // namespace

int main() {
    try {
        const Scratch scratch;
        const auto support = scratch.path / "Application Support";
        const auto storage = support.u8string();
        const auto cache = support / "cache";
        const auto save = support / "savedata" / "slot1";
        const auto backup = support / "Save Backups" / "previous.zip";
        int64_t bytes = -1;
        Require(aether_runtime_cache_measure(storage.c_str(), &bytes) && bytes == 0,
                "Missing cache must measure as empty.");
        Require(aether_runtime_cache_clear(storage.c_str()), "Clearing a missing cache must succeed.");
        Require(!aether_runtime_cache_clear(""), "An empty storage path must be rejected.");

        Put(cache / "game" / "texture.bin", "texture");
        Put(cache / ".partial", "1234");
        Put(save, "save data");
        Put(backup, "previous save");
#if !defined(_WIN32)
        fs::create_directory_symlink(save.parent_path(), cache / "linked-saves");
        fs::create_symlink(backup, cache / "linked-backup");
#endif
        Require(aether_runtime_cache_measure(storage.c_str(), &bytes) && bytes == 11,
                "Only regular cache files, including hidden files, count toward usage.");
        Require(aether_runtime_cache_clear(storage.c_str()), "Could not clear cache.");
        Require(!fs::exists(cache), "Cache entries must be cleared.");
        Require(aether_runtime_cache_measure(storage.c_str(), &bytes) && bytes == 0,
                "Cleared cache must measure as empty.");
        Require(fs::file_size(save) == 9 && fs::file_size(backup) == 13,
                "Clearing must preserve save and backup data.");
#if !defined(_WIN32)
        fs::create_directory_symlink(save.parent_path(), cache);
        Require(!aether_runtime_cache_measure(storage.c_str(), &bytes), "A linked cache root must be rejected.");
        Require(!aether_runtime_cache_clear(storage.c_str()), "A linked cache root must remain untouched.");
        Require(fs::is_symlink(cache) && fs::file_size(save) == 9,
                "Clearing a linked root must preserve the link and the save.");
#endif
        const auto isolated = (scratch.path / "Isolated").u8string();
        const auto library = (scratch.path / "Old Container" / "Games").u8string();
        const auto new_library = (scratch.path / "New Container" / "Games").u8string();
        const auto first = (fs::u8path(library) / "Game").u8string();
        const auto moved = (fs::u8path(new_library) / "Game").u8string();
        const auto second = (fs::u8path(library) / "Second Game").u8string();
        const auto outside = (scratch.path / "External" / "Game").u8string();
        const auto write_cache = [&](const std::string &game, const char *data) {
            const auto directory = aether::native_host::PrepareRuntimeGameCache(
                isolated.c_str(), game.c_str(), library.c_str());
            Require(!directory.empty(), "Could not prepare a game cache.");
            Put(fs::u8path(directory) / "fixture", data);
        };
        write_cache(first, "first");
        write_cache(second, "second");
        write_cache(outside, "external");
        Put(fs::u8path(first) / "savedata" / "slot1", "save");
        Require(aether_runtime_cache_measure_game(isolated.c_str(), moved.c_str(), new_library.c_str(), &bytes) &&
                bytes == 5, "Managed game caches must survive container moves.");
        Require(aether_runtime_cache_clear_game(isolated.c_str(), first.c_str(), library.c_str()),
                "A single game's cache must be clearable.");
        Require(aether_runtime_cache_measure_game(isolated.c_str(), moved.c_str(), new_library.c_str(), &bytes) &&
                bytes == 0, "The selected cache was not cleared.");
        Require(aether_runtime_cache_measure_game(isolated.c_str(), outside.c_str(), library.c_str(), &bytes) &&
                bytes == 8, "External games with matching names must retain their own caches.");
        Require(aether_runtime_cache_measure(isolated.c_str(), &bytes) && bytes == 14,
                "Other caches must remain visible to the app-wide cache tools.");
        Require(fs::file_size(fs::u8path(first) / "savedata" / "slot1") == 4,
                "Game cache cleanup must preserve the game's saves.");
#if !defined(_WIN32)
        const auto linked_storage = (scratch.path / "Linked Storage").u8string();
        fs::create_directories(fs::u8path(linked_storage) / "cache");
        fs::create_directory_symlink(support, fs::u8path(linked_storage) / "cache" / "games");
        Require(!aether_runtime_cache_clear_game(linked_storage.c_str(), first.c_str(), library.c_str()),
                "Cleanup must reject linked game cache parents.");
#endif
        std::cout << "Native cache usage and cleanup passed.\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
