#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// The host supplies already authorized filesystem paths. A null backup_path
// exports into archive_path. A non-null backup_path restores archive_path and
// retains previous saves at backup_path. Result is UTF-8 JSON; release it
// using aether_save_exchange_free.
__attribute__((visibility("default"))) char *aether_save_exchange(
    const char *game_path, const char *user_root, const char *title, const char *runtime,
    const char *launch_file, const char *archive_path, const char *backup_path);

// Hosts with a relocatable managed library pass its current absolute path.
__attribute__((visibility("default"))) char *aether_save_exchange_with_library(
    const char *game_path, const char *user_root, const char *title, const char *runtime,
    const char *launch_file, const char *archive_path, const char *backup_path, const char *managed_library);
// iOS save exchange can recover the bank named by the original managed card path.
__attribute__((visibility("default"))) char *aether_save_exchange_ios_game(
    const char *game_path, const char *user_root, const char *title, const char *runtime,
    const char *launch_file, const char *archive_path, const char *backup_path, const char *managed_library,
    const char *prior_game_root);
// Resolve the authorized library game's automatic cloud bank using its actual
// launch selection. Null means no supported game-local bank. Free a result
// with aether_save_exchange_free.
__attribute__((visibility("default"))) char *aether_save_sync_route_ios_game(
    const char *game_path, const char *runtime, const char *launch_file);
// Inspect a dedicated iOS directory player's actual storage without opening
// the game or creating a bank. Returns {path,game,bank} or {reason}, using the
// same ownership as the native route. The caller retains the folder grant.
__attribute__((visibility("default"))) char *aether_save_sync_route_ios_dedicated_game(
    const char *game_path, const char *user_root, const char *runtime);
// Explicit recovery from an authorized legacy Minori store into an empty
// game-local bank. The result contains error and count; free it as below.
__attribute__((visibility("default"))) char *aether_recover_minori_legacy_saves(
    const char *game_path, const char *legacy_root);
__attribute__((visibility("default"))) void aether_save_exchange_free(char *result);

#ifdef __cplusplus
}
#endif
