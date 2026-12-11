#pragma once

#include "aether/native_host/save_archive.h"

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
};

struct SaveLocations {
    SaveBanks for_export;
    SaveBanks for_restore;
    std::string export_error;
    std::string restore_error;
    // Banks with app-local data that may need to be brought forward before
    // restoring into their game-local location.
    std::map<std::string, std::filesystem::path> migration_sources;
};

// Computes the paths and allowed files for the selected game without creating
// any files. These paths follow the Godot library's backup rules.
SaveLocations ResolveSaveLocations(const SaveLocationRequest &request);

SaveArchiveResult ExportGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                       const std::filesystem::path &output);

// Checks the entire archive, prepares the selected local banks, then backs
// up current saves and applies the restore. Use an authorized user_root.
SaveArchiveResult RestoreGameSaveArchive(std::string_view title, const SaveLocationRequest &request,
                                        const std::filesystem::path &input,
                                        const std::filesystem::path &backup);

} // namespace aether::native_host
