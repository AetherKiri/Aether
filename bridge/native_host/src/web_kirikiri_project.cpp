#include "web_kirikiri_project.h"

#include "aether/native_host/launch_router.h"

#include <algorithm>
#include <cctype>
#include <filesystem>
#include <fstream>
#include <stdexcept>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;

bool SavedataName(std::string_view name) {
    constexpr std::string_view savedata = "savedata";
    return std::equal(name.begin(), name.end(), savedata.begin(), savedata.end(),
        [](unsigned char letter, char lower) { return std::tolower(letter) == lower; });
}

void LinkProjectDirectory(const fs::path &source, const fs::path &alias, const fs::path &bank,
                          bool seed, bool link_data = true) {
    fs::create_directories(alias);
    fs::create_directory_symlink(bank, alias / "savedata");
    for (const auto &entry : fs::directory_iterator(source)) {
        const auto name = entry.path().filename();
        if (SavedataName(name.u8string()) && entry.is_directory()) {
            if (seed) {
                fs::copy(entry.path(), bank, fs::copy_options::recursive |
                    fs::copy_options::skip_existing | fs::copy_options::skip_symlinks);
            }
            if (name != "savedata") fs::create_directory_symlink(bank, alias / name);
        } else if (link_data && name == "data" && entry.is_directory() &&
                   fs::is_regular_file(entry.path() / "startup.tjs")) {
            // The engine can start a loose project with data/ as its current directory.
            LinkProjectDirectory(entry.path(), alias / name, bank, seed, false);
        } else if (name != "savedata") {
            fs::create_symlink(entry.path(), alias / name);
        }
    }
}
} // namespace

std::string PrepareLegacyWebKirikiriEntry(const LaunchRoute &route) {
    const auto source = fs::u8path(route.root).lexically_normal();
    const auto relative = source.lexically_relative("/userfs/aether-flutter/games");
    if (relative.empty()) return route.entry;
    const auto card = relative.begin()->u8string();
    if (card.empty() || !std::all_of(card.begin(), card.end(), [](char letter) {
            return (letter >= 'a' && letter <= 'z') || (letter >= '0' && letter <= '9') ||
                letter == '-' || letter == '_';
        })) return route.entry;

    // KiriKiri derives System.dataPath from the project directory name. A
    // transient alias gives it the existing card's ID without moving its files
    // or writing symlinks into either of the persistent IDBFS mounts.
    const std::string id = "flutter-" + card;
    const auto alias = fs::path("/webgames") / id;
    const auto bank = fs::path("/userfs/aetherkiri/savedata") / id;
    const auto marker = fs::path("/userfs/aetherkiri/imported-flutter") / id;
    const bool seed = !fs::exists(marker);
    fs::create_directories(bank);
    fs::remove_all(alias);
    LinkProjectDirectory(source, alias, bank, seed);
    if (seed) {
        // Only the card's own files have a known owner. Leave any old shared
        // basename bank intact and use the marker to respect later deletions.
        fs::create_directories(marker.parent_path());
        std::ofstream done(marker);
        done.close();
        if (!done) throw std::runtime_error("Could not record the migrated KiriKiri saves.");
    }

    const auto entry = fs::u8path(route.entry).lexically_normal();
    if (entry == source) return alias.u8string();
    return (alias / entry.lexically_relative(source)).u8string();
}

} // namespace aether::native_host
