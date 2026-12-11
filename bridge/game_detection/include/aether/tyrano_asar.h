#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace aether::game_detection {

class File;

struct TyranoAsarMember {
    std::string relative;
    uint64_t size;
    uint64_t offset; // Absolute offset for a packed file, zero for an unpacked file.
    bool unpacked;
};

// Verifies the Pickle index and required TyranoScript markers. Pass members
// to retrieve the validated payload layout. Unpacked files must be verified
// against the filesystem before use.
bool ReadTyranoAsarIndex(File &file, std::vector<TyranoAsarMember> *members = nullptr);

} // namespace aether::game_detection
