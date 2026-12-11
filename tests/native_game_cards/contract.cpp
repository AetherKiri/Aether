#include "aether/native_host/game_cards.h"

#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string_view>

namespace {

namespace fs = std::filesystem;
using nlohmann::json;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

json Consume(char *result) {
    std::unique_ptr<char, decltype(&aether_game_cards_free_json)> text(result, aether_game_cards_free_json);
    return text ? json::parse(text.get()) : json(nullptr);
}

json Parse(std::string_view input) {
    return Consume(aether_game_cards_parse_json(input.data(), input.size()));
}

void CheckRecords() {
    const auto legacy = Parse(u8R"([
        {"path":"/old/content/未移行 🌙","title":"","name":"旧カード","bookmark":"old",
         "engine":"fake","launchFile":"sub\\Scene.HCB","lastPlayed":1700000000,
         "playDurationSeconds":137,"coverPath":"/old/images/private"},
        {"path":"/old/content/Auto","launchFile":""},
        {"path":"/old/content/No selection"},
        {"path":"/old/content/Escape","launchFile":"../../Escape.xp3"}
    ])");
    Check(legacy.is_array() && legacy.size() == 4, "read original Godot catalog");
    Check(legacy[0] == json{{"title", u8"旧カード"}, {"locationName", u8"未移行 🌙"},
                           {"launchFile", "sub/Scene.HCB"}, {"lastPlayed", 1700000000000LL},
                           {"playDurationSeconds", 137}}, "project only portable fields and convert timestamp");
    Check(legacy[1]["launchFile"] == "" && !legacy[2].contains("launchFile"), "preserve automatic vs absent selection");
    Check(legacy[3]["invalidLaunchFile"] == true && !legacy[3].contains("launchFile"), "do not silently discard a bad launch choice");

    const auto direct_legacy = Parse(R"([
        {"path":"C:\\old\\Games\\B-Story.HCB","archiveFileEntry":true,"launchFile":"Decoy.hcb"},
        {"path":"/old/content/Looks-Like-Archive.xp3","type":"Archive","launchFile":"Actual.xp3"},
        {"path":"/old/content/Other.AIN","archiveFileEntry":true},
        {"path":"/old/content/Legacy.a","archiveFileEntry":true},
        {"path":"/old/content/Unrecognized.bin","archiveFileEntry":true},
        {"path":"/old/content/Looks-Like-Archive.xp3/","archiveFileEntry":true,"launchFile":"Actual.xp3"},
        {"path":"/old/content/Manual","launchFile":"Other.AIN"}
    ])");
    Check(direct_legacy[0]["directFile"] == "B-Story.HCB" && !direct_legacy[0].contains("launchFile"),
          "use the explicit legacy file identity rather than a directory launch choice");
    Check(!direct_legacy[1].contains("directFile") && direct_legacy[1]["launchFile"] == "Actual.xp3",
          "an archive suffix alone cannot establish that a legacy path names a file");
    Check(direct_legacy[2]["directFile"] == "Other.AIN" && direct_legacy[3]["directFile"] == "Legacy.a",
          "retain the original basename of directory-engine archive files");
    Check(direct_legacy[4]["invalidLaunchFile"] == true && !direct_legacy[4].contains("directFile"),
          "a marked file with an unsupported type does not become an automatic directory");
    Check(!direct_legacy[5].contains("directFile") && direct_legacy[5]["launchFile"] == "Actual.xp3",
          "an explicit trailing directory separator still denotes a directory");
    Check(direct_legacy[6]["invalidLaunchFile"] == true && !direct_legacy[6].contains("launchFile"),
          "directory-engine archive files are not manual launch choices");

    const auto exported = Parse(R"({"format":"aether.godot-games","version":1,"games":[
        {"title":"Portable","locationName":"vol/share/Game","launchFile":"A-Route.XP3",
         "path":"/untrusted", "lastPlayed":-4,"playDurationSeconds":120.0}]})");
    Check(exported[0] == json{{"title", "Portable"}, {"locationName", "Game"},
                              {"launchFile", "A-Route.XP3"}, {"lastPlayed", 0},
                              {"playDurationSeconds", 120}}, "read versioned export and keep only the display filename");
    const auto invalid = Parse(R"({"format":"aether.godot-games","version":1,"games":[
        {"title":"Invalid","invalidLaunchFile":true}]})");
    Check(invalid[0]["invalidLaunchFile"] == true && !invalid[0].contains("launchFile"),
          "project the export's invalid-entry flag without using an automatic choice");
    const auto direct = Parse(R"({"format":"aether.godot-games","version":1,"games":[
        {"title":"XP3 file","directFile":"Game.XP3","launchFile":"Other.XP3"},
        {"title":"HCB file","directFile":"Game.hcb"},
        {"title":"Executable","directFile":"Game.exe"},
        {"title":"AIN file","directFile":"Game.AIN"},
        {"title":"A file","directFile":"Game.a"},
        {"title":"Traversal","directFile":"../Game.hcb"},
        {"title":"Subpath","directFile":"Script/Game.hcb"},
        {"title":"Absolute","directFile":"/old/Game.hcb"},
        {"title":"Empty","directFile":""}]})");
    Check(direct[0]["directFile"] == "Game.XP3" && !direct[0].contains("launchFile") &&
          direct[1]["directFile"] == "Game.hcb" && direct[2]["directFile"] == "Game.exe" &&
          direct[3]["directFile"] == "Game.AIN" && direct[4]["directFile"] == "Game.a",
          "carry a supported basename without a competing launch hint");
    for (size_t index = 5; index < direct.size(); ++index) {
        Check(direct[index]["invalidLaunchFile"] == true && !direct[index].contains("directFile"),
              "direct hints must be safe, nonempty basenames");
    }
    Check(Parse(R"({"format":"aether.godot-games","version":9,"games":[]})").is_null(), "reject unsupported version");
    Check(Parse(R"({"format":"other","version":1,"games":[]})").is_null(), "reject unrelated backup");
    Check(Parse("[{}").is_null(), "reject malformed JSON");
    Check(Parse("[]") == json::array(), "empty catalog is valid");
    const std::string embedded_nul{"[]\0[]", 5};
    Check(Parse(embedded_nul).is_null(), "reject embedded null bytes");
    std::string large = "[]";
    large.resize(AETHER_GAME_CARDS_MAXIMUM_BYTES, ' ');
    Check(Parse(large) == json::array(), "accept exact transport limit");
    large.push_back(' ');
    Check(Parse(large).is_null(), "reject over-limit input");
}

struct Scratch {
    const fs::path root = fs::temp_directory_path() / ("aether-game-cards-" +
        std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));

    Scratch() { Check(fs::create_directory(root), "create fixture directory"); }
    ~Scratch() {
        std::error_code ignored;
        fs::remove_all(root, ignored);
    }
};

void CheckFiles() {
    const Scratch scratch;
    const auto game = scratch.root / "Game";
    const auto nested = game / "routes";
    const auto entry = nested / "B-Route.HCB";
    fs::create_directories(nested);
    std::ofstream(entry) << "authored file for portable entry validation";
    const auto source = scratch.root / "old.json";
    std::ofstream(source) << R"([{"path":"/old/Game","launchFile":"routes/B-Route.HCB"}])";
    const auto cards = Consume(aether_game_cards_read_json(source.u8string().c_str()));
    Check(cards[0]["launchFile"] == "routes/B-Route.HCB", "read selected backup as bytes");

    const auto validate = [&](const char *relative) {
        return Consume(aether_game_cards_validate_entry_json(game.u8string().c_str(), relative));
    };
    Check(validate("routes/B-Route.HCB") == json{{"reason", ""}, {"launchFile", "routes/B-Route.HCB"}},
          "delegate a contained file to the normal selector");
    Check(validate("Missing.HCB")["reason"] == "entry_missing", "reject a missing entry");
    for (const auto *outside : {"../Outside.HCB", "/outside/HCB.hcb", "C:\\Game\\File.hcb"}) {
        Check(validate(outside)["reason"] == "entry_outside_game", "reject paths outside the selected folder");
    }
    const auto outside = scratch.root / "Outside.HCB";
    std::ofstream(outside) << "outside";
    fs::create_symlink(outside, game / "Escape.HCB");
    fs::create_symlink(entry, game / "Contained.HCB");
    Check(validate("Escape.HCB")["reason"] == "entry_outside_game", "resolve symlinks before checking the game boundary");
    Check(validate("Contained.HCB")["launchFile"] == "Contained.HCB", "keep aliases within the game");

    std::ofstream(game / "Game.AIN") << "AIN fixture";
    std::ofstream(game / "Library.a") << "archive file";
    Check(validate("Game.AIN")["reason"] == "unsupported_entry", "AIN without directory markers is unsupported");
    Check(validate("Library.a")["reason"] == "unsupported_entry", "an arbitrary a file is unsupported");
    std::ofstream(game / "System40.ini") << "CodeName = Game.AIN\n";
    Check(validate("Game.AIN") == json{{"reason", ""}, {"launchFile", "Game.AIN"}},
          "authorize a recognized AIN archive identity");
    Check(validate("Library.a") == json{{"reason", ""}, {"launchFile", "Library.a"}},
          "authorize an a file using the containing game's metadata");
    fs::create_directory(game / "Folder.AIN");
    Check(validate("Folder.AIN")["reason"] == "unsupported_entry", "an archive identity must name a file");
    std::ofstream(nested / "Game.AIN") << "nested AIN";
    Check(validate("routes/Game.AIN")["reason"] == "entry_outside_game", "an archive identity must be a basename");
    fs::create_symlink(outside, game / "Escape.a");
    Check(validate("Escape.a")["reason"] == "entry_outside_game", "an archive identity cannot escape through a symlink");
}

} // namespace

int main() {
    try {
        CheckRecords();
        CheckFiles();
        std::cout << "Godot card projection and authorized launch entry checks passed\n";
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
