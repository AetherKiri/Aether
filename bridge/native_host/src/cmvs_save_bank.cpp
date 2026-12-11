#include "aether/native_host/cmvs_save_bank.h"

#include "save_bank_files.h"
#include "save_path_key.h"

#include <iterator>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;

bool IsCmvsSaveFile(std::string_view name) {
    // Matches the CMVS/CVNS storage importer's portable system, config and slot files.
    constexpr std::string_view files[] = {
        "system.dat", "system.bak", "save000.bak",
        "cmvs.cfg", "cmvs.cfg.bak", "cvns.cfg", "cvns.cfg.bak"};
    if (std::find(std::begin(files), std::end(files), name) != std::end(files)) return true;
    return name.size() == 11 && name.compare(0, 4, "save") == 0 && name.compare(7, 4, ".dat") == 0 &&
        name.substr(4, 3).find_first_not_of("0123456789") == std::string_view::npos;
}

CmvsExportBank ListCmvsSaveFiles(const fs::path &bank) {
    CmvsExportBank result{bank, {}, {}};
    std::error_code error;
    fs::directory_iterator it(bank, error), end;
    if (error == std::errc::no_such_file_or_directory) return {{}, {}, "no_saves"};
    for (; !error && it != end; it.increment(error)) {
        auto name = it->path().filename().u8string();
        if (!IsCmvsSaveFile(name)) continue;
        const auto status = it->symlink_status(error);
        if (error) break;
        if (fs::is_symlink(status)) return {{}, {}, "unsafe_path"};
        if (fs::is_regular_file(status)) result.files.push_back(std::move(name));
    }
    if (error) return {{}, {}, "read_failed"};
    if (result.files.empty()) return {{}, {}, "no_saves"};
    std::sort(result.files.begin(), result.files.end());
    return result;
}

} // namespace

std::filesystem::path CmvsSaveBankPath(const std::filesystem::path &user_root, std::string_view canonical_game) {
    return user_root / "cmvs" / Hex64(Fnv(canonical_game));
}

bool IsCmvsHostSaveFile(std::string_view relative) {
    if (relative.find('/') != relative.npos) return false;
    if (relative == ".cmvs-system.lock" || relative == ".cmvs-legacy-imported") return true;
    constexpr std::string_view suffix = ".tmp";
    if (relative.size() <= suffix.size() || relative.substr(relative.size() - suffix.size()) != suffix) return false;
    return relative.compare(0, 13, ".cmvs-system-") == 0 || relative.compare(0, 13, ".cmvs-import-") == 0 ||
        (relative.front() == '.' && IsCmvsSaveFile(relative.substr(1, relative.size() - suffix.size() - 1)));
}

CmvsExportBank ResolveCmvsExportBank(const std::filesystem::path &game_root, const std::filesystem::path &user_root) {
    if (!game_root.is_absolute() || !user_root.is_absolute()) return {{}, {}, "save_location_unavailable"};
    std::error_code error;
    const auto game = std::filesystem::canonical(game_root, error);
    if (error || !std::filesystem::is_directory(game, error)) return {{}, {}, "save_location_unavailable"};

    const auto local = game / "savedata";
    const auto status = std::filesystem::symlink_status(local, error);
    if (std::filesystem::is_symlink(status)) return {{}, {}, "unsafe_path"};
    if (error && error != std::errc::no_such_file_or_directory) return {{}, {}, "read_failed"};
    if (std::filesystem::is_directory(status)) return ListCmvsSaveFiles(local);

    const auto user = user_root.lexically_normal();
    const auto bank = CmvsSaveBankPath(user, game.generic_u8string());
    if (!SafeBankBelow(user, bank)) return {{}, {}, "unsafe_path"};
    return ListCmvsSaveFiles(bank);
}

} // namespace aether::native_host
