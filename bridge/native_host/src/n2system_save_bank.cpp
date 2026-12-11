#include "aether/native_host/n2system_save_bank.h"

#include "aether/game_detection.h"
#include "path_utils.h"
#include "save_bank_files.h"

#include <algorithm>

namespace aether::native_host {
namespace fs = std::filesystem;

N2SystemSaveBank ResolveN2SystemSaveBank(const fs::path &game, const fs::path &user,
                                       const std::string &identity, N2SystemMigrationFiles pending) {
    if (identity.empty() || !game.is_absolute()) return {};
    std::error_code error;
    if (!fs::is_directory(game, error) || error) return {{}, {}, "save_location_unavailable"};

    const auto directory = "AetherN2System/" + identity;
    const auto savedata = game / "savedata";
    const auto local = savedata / fs::u8path(directory);
    auto component = game;
    for (const auto &part : local.lexically_relative(game)) {
        component /= part;
        if (fs::is_symlink(fs::symlink_status(component, error))) return {{}, {}, "unsafe_path"};
        if (error) break;
    }
    const auto source = user.empty() ? fs::path{} : user / "savedata" / fs::u8path(identity);
    if (CanWriteSaveBank(game, local)) {
        N2SystemSaveBank bank{savedata, {}, {}, directory};
        if (!pending || !user.is_absolute() || !SafeBankBelow(user, source) || !fs::is_directory(source, error)) {
            return bank;
        }
        if (!pending(game.u8string(), user.u8string(), identity, bank.migration_files)) {
            return {{}, {}, "read_failed"};
        }
        for (const auto &file : bank.migration_files) {
            if (!IsN2SystemSaveFile(file) ||
                !SafeBankBelow(source, source / fs::u8path(file).parent_path())) return {{}, {}, "unsafe_path"};
        }
        if (!bank.migration_files.empty()) bank.migration_source = source;
        return bank;
    }
    if (!user.is_absolute()) return {{}, {}, "save_location_unavailable"};
    if (!SafeBankBelow(user, source)) return {{}, {}, "unsafe_path"};
    return {source, directory, {}, directory};
}

bool IsN2SystemSaveFile(std::string_view relative) {
    const auto slash = relative.find('/');
    if (slash == relative.npos || relative.find_first_of("\\:") != relative.npos ||
        relative.find('\0') != relative.npos) return false;
    const auto slot = relative.substr(0, slash);
    const auto file = relative.substr(slash + 1);
    const auto suffix = game_detection::DiskFiles().Lower(game_detection::paths::Extension(file));
    return file.find('/') == file.npos && (suffix == "sav" || suffix == "npf") &&
        (slot == "common" || (!slot.empty() && slot.size() <= 10 &&
            std::all_of(slot.begin(), slot.end(), [](char c) { return c >= '0' && c <= '9'; })));
}

} // namespace aether::native_host
