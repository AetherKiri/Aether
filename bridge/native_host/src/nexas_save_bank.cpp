#include "aether/native_host/nexas_save_bank.h"
#include "save_bank_files.h"
#include "save_path_key.h"

#include <fstream>

namespace aether::native_host {
namespace fs = std::filesystem;

NexasSaveBank InspectNexasSaveBank(const fs::path &game, const fs::path &user) {
    if (!game.is_absolute() || !user.is_absolute()) return {{}, "save_location_unavailable"};
    std::error_code ec;
    const auto directory = fs::is_regular_file(game, ec) ? game.parent_path() : game;
    const auto canonical = fs::canonical(directory, ec);
    if (ec || !fs::is_directory(canonical, ec)) return {{}, "save_location_unavailable"};
    return InspectNexasSaveBankForPath(canonical, user);
}

bool IsNexasSlotLock(std::string_view relative) {
    constexpr std::string_view prefix = "retail-protected/save";
    if (relative.substr(0, prefix.size()) != prefix) return false;
    const auto slot = relative.substr(prefix.size());
    return slot.size() >= 3 && slot.find_first_not_of("0123456789") == slot.npos;
}

NexasSaveBank InspectNexasSaveBankForPath(const fs::path &canonical_game, const fs::path &user) {
    if (!canonical_game.is_absolute() || !user.is_absolute()) return {{}, "save_location_unavailable"};
    const auto id = Hex64(Fnv(canonical_game.generic_u8string()));
    std::error_code ec;
    const auto scoped = user / "nexas_games" / id / "nexas";
    const auto flat = user / "nexas";
    if (!SafeBankBelow(user, flat)) return {{}, "unsafe_path"};
    const auto owner = flat / "LegacyOwner.txt";
    const auto marker = fs::symlink_status(owner, ec);
    if (!ec) {
        if (!fs::is_regular_file(marker)) return {{}, "unsafe_path"};
        const auto length = fs::file_size(owner, ec);
        if (ec) return {{}, "read_failed"};
        if (length > 17) return {{}, "ambiguous_save_location"};
        std::ifstream file(owner);
        std::string stored;
        if (!std::getline(file, stored) || stored.size() != 16 ||
            stored.find_first_not_of("0123456789abcdef") != stored.npos) return {{}, "ambiguous_save_location"};
        if (stored == id) return {flat, {}};
    } else if (ec == std::errc::no_such_file_or_directory) {
        // ec247c58 binds these unowned files to the next game opened. A preview
        // cannot identify their owner, and restoring elsewhere would be invisible on launch.
        fs::directory_iterator entries(flat, ec);
        if (ec != std::errc::no_such_file_or_directory) {
            for (fs::directory_iterator end; !ec && entries != end; entries.increment(ec)) {
                const auto path = entries->path();
                if (path.filename() == "GlobalProfile.dat" || path.extension() == ".nxs")
                    return {{}, "ambiguous_save_location"};
                if (path.filename() != "Save") continue;
                const auto status = entries->symlink_status(ec);
                if (ec || fs::is_symlink(status)) return {{}, "unsafe_path"};
                if (!fs::is_directory(status)) continue;
                for (fs::directory_iterator files(path, ec); !ec && files != end; files.increment(ec)) {
                    if (files->path().extension() == ".dat") return {{}, "ambiguous_save_location"};
                }
                if (ec) return {{}, "read_failed"};
            }
            if (ec) return {{}, "read_failed"};
        }
    } else {
        return {{}, "read_failed"};
    }
    return SafeBankBelow(user, scoped) ? NexasSaveBank{scoped, {}} : NexasSaveBank{{}, "unsafe_path"};
}
} // namespace aether::native_host
