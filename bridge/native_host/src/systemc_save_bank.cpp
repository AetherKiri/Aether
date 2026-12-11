#include "aether/native_host/systemc_save_bank.h"

#include "save_bank_files.h"
#include "systemc/runtime.h"

namespace aether::native_host {
namespace fs = std::filesystem;

SystemCExportBank ResolveSystemCExportBank(const fs::path &game_root, const fs::path &legacy,
                                          const fs::path &authorized_root, const std::string &encoding) {
    const auto game = game_root.lexically_normal();
    std::error_code error;
    if (!game.is_absolute() || !fs::is_directory(game, error)) return {{}, {}, "save_location_unavailable"};
    const auto local = game / "savedata";
    if (!SafeBankBelow(game, local)) return {{}, {}, "unsafe_path"};
    SystemCExportBank result{local, {}, {}};
    const auto global = fs::symlink_status(local / "global.json", error);
    if (fs::is_symlink(global)) return {{}, {}, "unsafe_path"};
    if (error && error != std::errc::no_such_file_or_directory) return {{}, {}, "read_failed"};
    if (fs::exists(global) || legacy.empty()) return result;
    if (!authorized_root.is_absolute() || !SafeBankBelow(authorized_root, legacy)) {
        return {{}, {}, "unsafe_path"};
    }
    for (const auto &name : aetherkiri::systemc::Runtime::LegacySaveMembers(
             game, local, legacy, encoding.empty() ? "AUTO" : encoding)) {
        result.files.emplace(name, legacy / fs::u8path(name));
    }
    return result;
}

} // namespace aether::native_host
