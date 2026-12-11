#pragma once

#include "aether/native_host/save_archive.h"

#include <optional>

namespace aether::native_host {

struct SaveLocationRequest {
    std::filesystem::path game_root;
    // The authorized application data directory containing legacy banks.
    std::filesystem::path user_root;
    std::string runtime;
    std::string launch_file;
    std::string startup_script;
    std::string rfvp_encoding;
    std::string rfvp_encoding_override;
    std::filesystem::path managed_library = {};
    std::filesystem::path prior_game_root = {}; // Original managed iOS card path.
};

struct SaveLocations {
    SaveBanks for_export;
    SaveBanks for_restore;
    std::string export_error;
    std::string restore_error;
    // Banks that may need to be brought forward before restoring saves.
    std::map<std::string, std::filesystem::path> migration_sources;
    // Files startup would copy from the active N2System app bank.
    SaveArchiveFiles export_overlay;
    std::string n2system_profile;
};

// Computes the paths and allowed files for the selected game without creating
// any files. These paths follow the Godot library's backup rules.
SaveLocations ResolveSaveLocations(const SaveLocationRequest &request);

// Returns the selected per-game host root for the provider's legacy migration.
std::filesystem::path SystemCLegacyWritableRoot(const std::filesystem::path &game_root,
                                               const std::filesystem::path &user_root);
std::filesystem::path SystemCLegacyWritableRoot(const SaveLocationRequest &request);

// CatSystem2 uses this base to select a per-game fallback when savedata cannot be created.
std::filesystem::path CatSystem2WritableRoot(const std::filesystem::path &game_root,
                                             const std::filesystem::path &user_root);

// Prepares the game-local WA2 flags bank using the same migration rules as
// archive restore. An empty path means the flags directory is unavailable.
std::filesystem::path PrepareWa2SystemFlags(const std::filesystem::path &game_root,
                                            const std::filesystem::path &user_root);

// Prepares TyranoScript's game-local bank and returns its storage file.
std::filesystem::path PrepareTyranoStorage(const std::filesystem::path &game_root,
                                           const std::filesystem::path &user_root);

#if defined(__ANDROID__)
std::filesystem::path PrepareAndroidRenpyStorage(const SaveLocationRequest &request);
#elif defined(__linux__)
std::filesystem::path PrepareRenpyStorage(const std::filesystem::path &game_root,
                                         const std::filesystem::path &user_root,
                                         const std::filesystem::path &godot_user_root);
#endif

// Prepares the game-local QLIE bank, including an active Godot fallback if present.
std::filesystem::path PrepareQlieSaveDirectory(const SaveLocationRequest &request);

// Opens the pinned NeXAS provider against its application root after bringing
// forward an identified Godot bank. ZIP inspection never calls this helper.
std::filesystem::path PrepareNexasWritableRoot(const SaveLocationRequest &request);

// Prepares the current MAGES profile bank and returns the engine's writable root.
std::filesystem::path PrepareMagesWritableRoot(const std::filesystem::path &game_root,
                                               const std::filesystem::path &user_root);

// Prepares the managed Majiro bank and returns the engine's writable root.
std::filesystem::path PrepareMajiroWritableRoot(const std::filesystem::path &game_root,
                                                const std::filesystem::path &user_root,
                                                const std::filesystem::path &managed_library);

// Use the portable YU-RIS bank and seed it once from the authorized legacy bank.
std::filesystem::path PrepareYurisWritableRoot(const SaveLocationRequest &request);
std::filesystem::path YurisLegacySaveRoot(const SaveLocationRequest &request);
std::optional<bool> YurisBankHasSaveFiles(const std::filesystem::path &bank);

#if defined(__APPLE__)
std::filesystem::path PrepareKaGuYaWritableRoot(const SaveLocationRequest &request);
#endif

SaveArchiveResult ExportGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                       const std::filesystem::path &output);

// Checks the entire archive, prepares the selected local banks, then backs
// up current saves and applies the restore. Use an authorized user_root.
SaveArchiveResult RestoreGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                        const std::filesystem::path &input,
                                        const std::filesystem::path &backup);

} // namespace aether::native_host
