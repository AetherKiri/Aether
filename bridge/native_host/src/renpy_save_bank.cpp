#include "aether/native_host/renpy_save_bank.h"

#include "renpy_save_storage.h"

#include <utility>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;

RenpyExportBank RenpyBankForExport(const fs::path &root) {
    RenpyExportBank result{root, {kRenpyMarker}, {}};
    std::error_code error;
    for (fs::directory_iterator it(root, error), end; !error && it != end; it.increment(error)) {
        auto name = it->path().filename().u8string();
        if (name.compare(0, kStagePrefix.size(), kStagePrefix) == 0 ||
            name.compare(0, kWriteProbePrefix.size(), kWriteProbePrefix) == 0) {
            result.exclude.push_back(std::move(name));
        }
    }
    if (error && error != std::errc::no_such_file_or_directory && error != std::errc::not_a_directory) {
        return {{}, {}, "read_failed"};
    }
    return result;
}
} // namespace

RenpyExportBank ResolveRenpyExportBank(const std::filesystem::path &game_root,
                                     const std::filesystem::path &user_root,
                                     std::string_view legacy_key) {
    const auto game = game_root.lexically_normal();
    const auto user = user_root.lexically_normal();
    std::error_code error;
    if (!game.is_absolute() || !user.is_absolute() || !fs::is_directory(game, error) ||
        legacy_key.size() != 64 || legacy_key.find_first_not_of("0123456789abcdef") != legacy_key.npos) {
        return {{}, {}, "save_location_unavailable"};
    }

    const auto local = game / "savedata";
    const auto status = fs::symlink_status(local, error);
    if (fs::is_symlink(status)) return {{}, {}, "unsafe_path"};
    if (error && error != std::errc::no_such_file_or_directory) return {{}, {}, "read_failed"};
    if (fs::is_directory(status) && HasRenpySave(local)) return RenpyBankForExport(local);

    const auto legacy = user / "renpy_saves" / fs::u8path(legacy_key);
    if (!SafeBankBelow(user, legacy)) return {{}, {}, "unsafe_path"};
    if (fs::is_directory(legacy, error) && HasRenpySave(legacy, false)) return RenpyBankForExport(legacy);
    if (error && error != std::errc::no_such_file_or_directory) return {{}, {}, "read_failed"};
    return RenpyBankForExport(local);
}

} // namespace aether::native_host
