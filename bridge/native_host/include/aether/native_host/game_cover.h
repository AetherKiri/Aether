#pragma once

#include <string>
#include <string_view>

namespace aether::native_host {

enum class GameCoverStatus { Ok, InvalidConfig, InvalidImage, FileError };

struct GameCover {
    GameCoverStatus status = GameCoverStatus::Ok;
    std::string path;
};

// Reads Godot's portable override first, then searches the game directory
// for a locally named cover. An explicit empty override disables discovery.
GameCover FindGameCover(const std::string &game_path);
const char *GameCoverStatusName(GameCoverStatus status);
GameCoverStatus ClearGameCover(const std::string &game_path);

// The adapter supplies a decoded and re-encoded PNG and its SHA-256 prefix.
GameCoverStatus SaveGameCover(const std::string &game_path, std::string_view png,
                             std::string_view digest_prefix);
GameCoverStatus SaveGameCover(const std::string &game_path, std::string_view png,
                              std::string_view digest_prefix, std::string_view source,
                              std::string_view vndb_id);

} // namespace aether::native_host
