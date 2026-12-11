#pragma once

#include "aether/native_host/game_cover.h"

#include <cstdint>
#include <vector>

namespace aether::native_host {

std::vector<uint8_t> AppleGameCoverPreview(const std::string &game_path, bool small);
std::vector<uint8_t> ReadAppleCoverImage(const std::string &image_path);
GameCoverStatus StoreAppleGameCover(const std::string &game_path, std::string_view png);
GameCoverStatus StoreAppleCoverImage(const std::string &game_path, std::string_view image,
                                     std::string_view source, std::string_view vndb_id = {});

} // namespace aether::native_host
