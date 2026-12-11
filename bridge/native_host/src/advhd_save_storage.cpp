#include "aether/native_host/advhd_save_storage.h"

#include "advhd/lua_vm.h"
#include "advhd/resources.h"
#include "advhd/save.h"
#include "save_bank_files.h"

#include <algorithm>
#include <cstdint>
#include <exception>
#include <string_view>
#include <utility>

namespace aether::native_host {
namespace {
namespace fs = std::filesystem;
namespace advhd = aetherkiri::advhd;

std::string AdvhdGameId(const fs::path &game_root) {
    const advhd::Resources resources(game_root);
    const char *archive = "Script.arc";
    auto game = std::vector<uint8_t>{};
    try {
        game = resources.read("GameInfo.lua", archive);
    } catch (const advhd::ResourceNotFound &) {
        archive = "Script2.arc";
        game = resources.read("GameInfo.lua", archive);
    }
    const auto variables = resources.read("VariableSize.lua", archive);
    const auto &abi = !game.empty() && game.front() == 0x1b ? game : variables;
    const bool modern = abi.size() > 13 && abi[0] == 0x1b && abi[4] == 0x53;
    advhd::LuaVm lua;
    if (modern) lua.reset(advhd::LuaVersion::Modern53);
    lua.load(game, "GameInfo.lua");
    lua.load(variables, "VariableSize.lua");
    lua.load(resources.read("VersionInfo.lua", archive), "VersionInfo.lua");
    const auto info = lua.call("getAppInfo");
    if (info.size() < 6) return {};
    const auto *id = std::get_if<std::string>(&info[3]);
    return id ? advhd::DecodeText(*id, modern) : std::string{};
}

std::string AdvhdBankName(std::string_view id) {
    uint64_t hash = 14695981039346656037ull;
    for (const unsigned char byte : id) hash = (hash ^ byte) * 1099511628211ull;
    return "advhd-" + std::to_string(hash);
}

bool RealDirectory(const fs::path &path) {
    if (!path.is_absolute()) return false;
    std::error_code error;
    return fs::is_directory(fs::symlink_status(path, error)) && !error;
}
} // namespace

SaveBank FindAdvhdLegacyBank(const fs::path &game, std::initializer_list<fs::path> user_roots, bool first_only) {
    if (!game.is_absolute() || std::none_of(user_roots.begin(), user_roots.end(), RealDirectory)) return {};
    std::string id;
    try {
        id = AdvhdGameId(game);
    } catch (const std::exception &) {
        return {};
    }
    if (id.empty()) return {};
    const auto key = AdvhdBankName(id);
    for (const auto &root : user_roots) {
        const auto bank = root / key;
        if (!RealDirectory(root) || bank == game / "savedata" || !SafeBankBelow(root, bank)) continue;
        try {
            auto files = advhd::SaveStore::read_only_files(bank, id, first_only);
            if (!files.empty()) return {bank, std::move(files)};
        } catch (const std::filesystem::filesystem_error &) {
            // An unavailable historical directory does not hide another eligible root.
        }
    }
    return {};
}

bool AdvhdAllowsLegacyExport(const fs::path &game) {
    const auto local = game / "savedata";
    if (!game.is_absolute() || !SafeBankBelow(game, local)) return false;
    std::error_code error;
    const auto marker = fs::symlink_status(local / kAdvhdSaveMigrationMarker, error);
    if (error && error != std::errc::no_such_file_or_directory) return false;
    if (fs::exists(marker)) return false;
    return !LegacyBankHasSaveFiles(game, {local, {}, {"cache", "font-faces", kAdvhdSaveMigrationStaging}});
}

} // namespace aether::native_host
