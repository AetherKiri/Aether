#include "aether/native_host/bgi_save_bank.h"

#include "save_bank_files.h"
#include "save_path_key.h"

namespace aether::native_host {
namespace fs = std::filesystem;

void AppendBgiSaveBankKeys(std::vector<fs::path> &keys, std::string_view game_path) {
    const auto hash = Fnv(game_path);
    const auto native = fs::path("bgi") / Hex64(hash, false);
    const auto historical = fs::path("bgi") / GodotHex(hash);
    keys.push_back(native);
    if (historical != native) keys.push_back(historical);
}

fs::path FindBgiLegacySaveBank(const fs::path &user_root, const std::vector<fs::path> &keys) {
    for (const auto &key : keys) {
        const auto bank = user_root / key;
        if (LegacyBankHasSaveFiles(user_root, {bank})) return bank;
    }
    return {};
}

BgiExportBank ResolveBgiExportBank(const fs::path &game_root, const fs::path &user_root) {
    auto game = game_root.lexically_normal();
    if (!game.has_filename() && game.has_relative_path()) game = game.parent_path();
    std::error_code error;
    if (!game.is_absolute() || !user_root.is_absolute() || !fs::is_directory(game, error)) {
        return {{}, "save_location_unavailable"};
    }

    const auto local = game / "savedata";
    const auto status = fs::symlink_status(local, error);
    if (fs::is_symlink(status)) return {{}, "unsafe_path"};
    if (error && error != std::errc::no_such_file_or_directory) return {{}, "read_failed"};
    if (fs::is_directory(status)) return {local, {}};

    std::vector<fs::path> keys;
    AppendBgiSaveBankKeys(keys, game.generic_u8string());
    auto legacy = FindBgiLegacySaveBank(user_root.lexically_normal(), keys);
    return {legacy.empty() ? local : legacy, {}};
}

} // namespace aether::native_host
