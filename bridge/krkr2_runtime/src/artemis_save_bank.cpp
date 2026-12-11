#include "aether/native_host/artemis_save_bank.h"

#include "runtime/ArtemisConfig.h"
#include "save_bank_files.h"
#include "storage/ArtemisVfs.h"
#include "storage/Sha1.h"

#include <algorithm>
#include <string>
#include <vector>

namespace aether::native_host {
namespace fs = std::filesystem;
namespace artemis = aetherinternal::artemis;

ArtemisSaveLayout ReadArtemisSaveLayout(const fs::path &game) {
    artemis::storage::ArtemisVfs vfs;
    std::vector<uint8_t> bytes;
    artemis::runtime::ArtemisConfig config;
    if (!vfs.Mount(game) || !vfs.ReadAll("system.ini", &bytes) ||
        !artemis::runtime::ArtemisConfig::Parse(std::string(bytes.begin(), bytes.end()), "WINDOWS", &config)) {
        return {};
    }

    auto &name = config.save_path;
    std::replace(name.begin(), name.end(), '\\', '/');
    if (name.find('\0') != name.npos || (name.size() >= 2 && name[1] == ':')) return {{}, {}, false, true};
    const auto configured = fs::u8path(name);
    if (configured.has_root_path() ||
        std::any_of(configured.begin(), configured.end(), [](const auto &part) { return part == ".."; })) {
        return {{}, {}, false, true};
    }
    std::string_view preference = name;
    while (preference.substr(0, 2) == "./") preference.remove_prefix(2);
    while (!preference.empty() && preference.back() == '/') preference.remove_suffix(1);
    std::string folded(preference);
    for (auto &c : folded) {
        if (c >= 'A' && c <= 'Z') c += 'a' - 'A';
    }
    const bool keyed = name.empty() || folded == "save" || folded == "savedata";
    auto relative = configured.lexically_normal();
    if (!relative.has_filename() && relative.has_relative_path()) relative = relative.parent_path();
    return {vfs.root(), relative, keyed};
}

fs::path ArtemisAutomaticSaveDirectory(const fs::path &game) {
    const auto layout = ReadArtemisSaveLayout(game);
    if (layout.unsafe || !layout.keyed || layout.relative.empty() ||
        layout.relative == "." || layout.relative != layout.relative.filename()) return {};
    return layout.game / layout.relative;
}

fs::path ArtemisApplicationBank(std::string_view identity, const fs::path &relative) {
    const auto digest = artemis::storage::ComputeSha1(identity.data(), identity.size());
    constexpr std::string_view hex = "0123456789abcdef";
    std::string key;
    key.reserve(20);
    for (size_t i = 0; i < 10; ++i) {
        key.push_back(hex[digest[i] >> 4]);
        key.push_back(hex[digest[i] & 0x0f]);
    }
    return fs::path(".artemis-games") / key / relative;
}

fs::path ArtemisExportBank(const fs::path &game, const fs::path &local, const fs::path &user,
                          const fs::path &legacy) {
    if (LegacyBankHasSaveFiles(user, {legacy, {}}) && !LegacyBankHasSaveFiles(game, {local, {}})) {
        return legacy;
    }
    return local;
}

ArtemisScopedExport ResolveArtemisScopedExport(const fs::path &game, const fs::path &user) {
    if (!game.is_absolute() || !user.is_absolute()) return {};
    const auto layout = ReadArtemisSaveLayout(game);
    if (layout.unsafe) return {{}, true};
    if (!layout.keyed || layout.relative.empty() || layout.relative == ".") return {};
    const auto local = layout.game / layout.relative;
    if (!SafeBankBelow(layout.game, local)) return {{}, true};
    const auto legacy = user / ArtemisApplicationBank(layout.game.generic_u8string(), layout.relative);
    return {ArtemisExportBank(layout.game, local, user, legacy), false, local};
}

} // namespace aether::native_host
