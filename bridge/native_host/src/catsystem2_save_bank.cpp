#include "aether/native_host/catsystem2_save_bank.h"

#include "save_bank_files.h"
#include "save_path_key.h"

namespace aether::native_host {
namespace fs = std::filesystem;

CatSystem2Storage ResolveCatSystem2SaveStorage(const fs::path &game, const fs::path &user,
                                             const fs::path &original_user) {
    if (user.empty()) return {};
    constexpr auto bank_prefix = "catsystem2/savedata/";
    std::error_code error;
    const auto canonical = fs::weakly_canonical(game, error);
    const auto identity = (error ? game : canonical).u8string();
    const auto relative = std::string(bank_prefix) + Hex64(Fnv(identity, kLegacyFnvOffset));
    for (const auto &root : {user, original_user}) {
        if (root.empty()) continue;
        const auto bank = root / relative;
        if (SafeBankBelow(root, bank) && fs::is_directory(bank, error)) return {root, bank, {}};
    }

    // Older backup metadata used Godot's signed formatting and unexpanded path.
    const auto older = ExistingLegacyKey(user, bank_prefix, Fnv(game.generic_u8string(), kLegacyFnvOffset), 16);
    return {user, user / relative,
            SafeBankBelow(user, older) && fs::is_directory(older, error) ? older : fs::path{}};
}

fs::path ResolveCatSystem2ExportBank(const fs::path &game, const fs::path &user) {
    if (!game.is_absolute() || !user.is_absolute()) return {};
    const auto local = game / "savedata";
    std::error_code error;
    const auto status = fs::symlink_status(local, error);
    if ((error && error != std::errc::no_such_file_or_directory) || fs::is_symlink(status)) return {};
    if (fs::is_directory(status)) return local;

    const auto storage = ResolveCatSystem2SaveStorage(game, user);
    if (!storage.older.empty()) return storage.older;
    if (SafeBankBelow(user, storage.fallback) && fs::is_directory(storage.fallback, error)) return storage.fallback;
    return {};
}

} // namespace aether::native_host
