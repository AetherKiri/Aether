#pragma once

#include "aether/native_host/save_archive.h"

#include <initializer_list>

namespace aether::native_host {

inline constexpr auto kAdvhdSaveMigrationMarker = ".aether-advhd-migrated";
inline constexpr auto kAdvhdSaveMigrationStaging = ".aether-advhd-migrated.tmp";

// Read only the game-ID-scoped historical bank. Roots are in host-specific
// preference order, and only files accepted by ADVHD's readers are selected.
SaveBank FindAdvhdLegacyBank(const std::filesystem::path &game,
                            std::initializer_list<std::filesystem::path> user_roots,
                            bool first_only = false);
bool AdvhdAllowsLegacyExport(const std::filesystem::path &game);

} // namespace aether::native_host
