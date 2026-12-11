#ifndef AETHERKIRI_N2SYSTEM_RUNTIME_H_
#define AETHERKIRI_N2SYSTEM_RUNTIME_H_
#include <string>
#include <vector>

namespace aetherkiri::n2system {
void RegisterRuntimeProvider();
// An empty result means this package cannot resolve the game's save profile.
std::string SaveIdentity(const std::string &game_root);
bool PendingMigrationFiles(const std::string &game_root, const std::string &writable_root,
                           const std::string &identity, std::vector<std::string> &files);
}
#endif
