#include "aether/native_host/save_exchange.h"

#include "aether/native_host/save_locations.h"
#include "aether/game_detection.h"

#include <nlohmann/json.hpp>

#include <cstdlib>
#include <cstring>

char *aether_save_exchange(const char *game_path, const char *user_root, const char *title, const char *runtime,
                          const char *launch_file, const char *archive_path, const char *backup_path) {
    return aether_save_exchange_with_library(game_path, user_root, title, runtime, launch_file,
                                              archive_path, backup_path, nullptr);
}

static char *ExchangeSaves(const char *game_path, const char *user_root, const char *title,
                           const char *runtime, const char *launch_file, const char *archive_path,
                           const char *backup_path, const char *managed_library, const char *prior_game_root) {
    namespace fs = std::filesystem;
    using namespace aether::native_host;
    if (!game_path || !user_root || !title || !runtime || !archive_path) return nullptr;
    try {
        auto root = fs::u8path(game_path);
        std::string selected(launch_file ? launch_file : "");
        if (aether::game_detection::DiskFiles().FileExists(game_path)) {
            if (selected.empty()) selected = root.filename().u8string();
            root = root.parent_path();
        }
        const char *encoding = std::getenv("AETHERKIRI_RFVP_ENCODING");
        const SaveLocationRequest request{root, fs::u8path(user_root), runtime, selected, {}, {},
                                          encoding ? encoding : "",
                                          managed_library ? fs::u8path(managed_library) : fs::path{},
                                          prior_game_root ? fs::u8path(prior_game_root) : fs::path{}};
        const auto archive = fs::u8path(archive_path);
        const auto report = backup_path ?
            RestoreGameSaveArchive(title, request, archive, fs::u8path(backup_path)) :
            ExportGameSaveArchive(title, request, archive);
        return strdup(nlohmann::json{
            {"error", report.error}, {"count", report.count}, {"bytes", report.bytes}, {"backedUp", report.backed_up},
        }.dump().c_str());
    } catch (...) {
        return nullptr;
    }
}

char *aether_save_exchange_with_library(const char *game_path, const char *user_root, const char *title,
                                       const char *runtime, const char *launch_file, const char *archive_path,
                                       const char *backup_path, const char *managed_library) {
    return ExchangeSaves(game_path, user_root, title, runtime, launch_file, archive_path, backup_path,
                         managed_library, nullptr);
}

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES)
char *aether_save_exchange_ios_game(const char *game_path, const char *user_root, const char *title,
                                   const char *runtime, const char *launch_file, const char *archive_path,
                                   const char *backup_path, const char *managed_library, const char *prior_game_root) {
    return ExchangeSaves(game_path, user_root, title, runtime, launch_file, archive_path, backup_path,
                         managed_library, prior_game_root);
}
#endif

void aether_save_exchange_free(char *result) {
    std::free(result);
}
