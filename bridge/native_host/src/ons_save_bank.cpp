#include "aether/native_host/ons_save_bank.h"

#include "save_bank_files.h"
#include "save_path_key.h"
#include "../../onscripter_runtime/include/onscripter_save_name.h"

namespace aether::native_host {
namespace fs = std::filesystem;

std::string OnsSaveDirectoryPrefix(const fs::path &game_root) {
    auto name = game_root.filename().u8string();
    if (name.empty()) name = "game";
    for (char &byte : name) {
        if (!((byte >= '0' && byte <= '9') || (byte >= 'a' && byte <= 'z') ||
              (byte >= 'A' && byte <= 'Z') || byte == '-' || byte == '_')) {
            byte = '_';
        }
    }
    return "onscripter_saves/" + name + "-";
}

bool FindMissingOnsSaveFiles(const fs::path &target, const std::vector<fs::path> &sources,
                             std::map<std::string, fs::path> &files) {
    std::error_code error;
    for (const auto &source : sources) {
        if (source == target) continue;
        fs::directory_iterator it(source, error), end;
        if (error == std::errc::no_such_file_or_directory || error == std::errc::permission_denied) continue;
        if (error) return false;
        for (; !error && it != end; it.increment(error)) {
            const auto name = it->path().filename().u8string();
            if (!aetherkiri::onscripter::IsOnsSaveName(name) || files.count(name)) continue;
            const auto status = it->symlink_status(error);
            if (error) return false;
            if (!fs::is_regular_file(status)) continue;

            if (!target.empty()) {
                const auto existing = fs::symlink_status(target / fs::u8path(name), error);
                if (error && error != std::errc::no_such_file_or_directory) return false;
                error.clear();
                if (existing.type() != fs::file_type::not_found) continue;
            }
            files.emplace(name, it->path());
        }
        if (error) return false;
    }
    return true;
}

OnsExportBank ResolveOnsExportBank(const fs::path &game_root, const fs::path &user_root) {
    auto game = game_root.lexically_normal();
    if (!game.has_filename() && game.has_relative_path()) game = game.parent_path();
    std::error_code error;
    if (!game.is_absolute() || !user_root.is_absolute() || !fs::is_directory(game, error)) {
        return {{}, {}, "save_location_unavailable"};
    }

    const auto local = game / "savedata";
    const auto status = fs::symlink_status(local, error);
    if (fs::is_symlink(status)) return {{}, {}, "unsafe_path"};
    if (error && error != std::errc::no_such_file_or_directory) return {{}, {}, "read_failed"};
    auto primary = fs::is_directory(status) ? local : fs::path{};

    const auto user = user_root.lexically_normal();
    const auto prefix = OnsSaveDirectoryPrefix(game);
    const auto key = Fnv(game.generic_u8string(), kLegacyFnvOffset);
    const auto current = user / fs::u8path(prefix + Hex64(key));
    const auto historical = user / fs::u8path(prefix + GodotHex(key, 16));
    std::vector<fs::path> sources;
    for (const auto &bank : {current, historical}) {
        if ((!sources.empty() && sources.front() == bank) ||
            !SafeBankBelow(user, bank) || !fs::is_directory(bank, error)) continue;
        if (primary.empty()) primary = bank;
        sources.push_back(bank);
    }
    sources.push_back(game);

    OnsExportBank result{primary.empty() ? local : primary, {}, {}};
    if (!FindMissingOnsSaveFiles(primary, sources, result.files)) return {{}, {}, "read_failed"};
    return result;
}

} // namespace aether::native_host
