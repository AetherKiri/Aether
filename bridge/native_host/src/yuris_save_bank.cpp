#include "aether/native_host/yuris_save_bank.h"

#include "aether/native_host/save_locations.h"
#include "save_bank_files.h"

namespace aether::native_host {
namespace fs = std::filesystem;

std::optional<bool> YurisBankHasSaveFiles(const fs::path &directory) {
    std::error_code error;
    for (fs::recursive_directory_iterator it(directory, error), end; !error && it != end; it.increment(error)) {
        const auto name = it->path().filename().u8string();
        const auto status = it->symlink_status(error);
        if (error) break;
        if (name.compare(0, kStagePrefix.size(), kStagePrefix) == 0 ||
            (it.depth() == 0 && name == "cache" && fs::is_directory(status))) {
            it.disable_recursion_pending();
        } else if (fs::is_regular_file(status) && !IsSystemSaveMetadata(name) &&
                   name.compare(0, kWriteProbePrefix.size(), kWriteProbePrefix) != 0) {
            // The root marker preserves the user's decision to clear local slots.
            if (name != kYurisMigrationMarker || it.depth() == 0) return true;
        }
    }
    return error ? std::nullopt : std::optional(false);
}

bool YurisBankIsUninitialized(const fs::path &local) {
    std::error_code error;
    return !fs::is_directory(local, error) || YurisBankHasSaveFiles(local) == false;
}

YurisExportBank ResolveYurisExportBank(const fs::path &game_root, const fs::path &user_root,
                                       std::string_view legacy_key) {
    const auto game = game_root.lexically_normal();
    std::error_code error;
    if (!game.is_absolute() || !user_root.is_absolute() || !fs::is_directory(game, error) ||
        legacy_key.size() != 64 || legacy_key.find_first_not_of("0123456789abcdef") != legacy_key.npos) {
        return {{}, "save_location_unavailable"};
    }

    const auto local = game / "savedata";
    const auto status = fs::symlink_status(local, error);
    if (fs::is_symlink(status)) return {{}, "unsafe_path"};
    if (error && error != std::errc::no_such_file_or_directory) return {{}, "read_failed"};
    if (!YurisBankIsUninitialized(local)) return {local, {}};

    const auto user = user_root.lexically_normal();
    const auto legacy = user / "yuris" / fs::u8path(legacy_key);
    if (!SafeBankBelow(user, legacy)) return {{}, "unsafe_path"};
    return {YurisBankHasSaveFiles(legacy) == true ? legacy : local, {}};
}

} // namespace aether::native_host
