#pragma once

#include <filesystem>
#include <string_view>

namespace aether::native_host {

struct ArtemisSaveLayout {
    std::filesystem::path game;
    std::filesystem::path relative;
    bool keyed = false;
    bool unsafe = false;
};

ArtemisSaveLayout ReadArtemisSaveLayout(const std::filesystem::path &game);
std::filesystem::path ArtemisAutomaticSaveDirectory(const std::filesystem::path &game);
std::filesystem::path ArtemisApplicationBank(std::string_view identity,
                                             const std::filesystem::path &relative);
std::filesystem::path ArtemisExportBank(const std::filesystem::path &game,
                                       const std::filesystem::path &local,
                                       const std::filesystem::path &user,
                                       const std::filesystem::path &legacy);

struct ArtemisScopedExport {
    std::filesystem::path bank;
    bool unsafe = false;
    std::filesystem::path local;
};

ArtemisScopedExport ResolveArtemisScopedExport(const std::filesystem::path &game,
                                               const std::filesystem::path &user);

} // namespace aether::native_host
