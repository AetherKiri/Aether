#pragma once

#include "aether/game_detection.h"
#include "path_utils.h"
#include "save_bank_files.h"

#include <algorithm>

namespace aether::native_host {

inline std::filesystem::path SiglusSaveDirectory(const std::filesystem::path &game) {
    const auto &files = aether::game_detection::DiskFiles();
    const auto plain = game / "savedata";
    const auto translation = game / "save_chs";
    if (files.DirectoryExists(translation.generic_u8string())) return translation;
    const auto localized = game / "savedata_zh";
    if (!files.DirectoryExists(localized.generic_u8string())) return plain;
    if (!SafeBankBelow(game, plain)) return localized;
    for (const auto &entry : files.List(plain.generic_u8string(), false)) {
        const auto &name = entry.name;
        if (!entry.directory && !entry.symlink && name.size() == 8 &&
            files.Lower(aether::game_detection::paths::Extension(name)) == "sav" &&
            std::all_of(name.begin(), name.begin() + 4, [](char digit) { return digit >= '0' && digit <= '9'; }) &&
            files.FileExists((plain / name).generic_u8string())) {
            return plain;
        }
    }
    return localized;
}

} // namespace aether::native_host
