#pragma once
#include <filesystem>
#include <cstdint>
#include <cstddef>

namespace aether::unity {
// Optional synchronous importer for an adjacent .assets.resS member. A
// positive result means the importer wrote the converted stream. Zero asks
// for normal extraction, a negative result aborts the private staging area.
using ReadMember = int (*)(void *, uint64_t, void *, size_t);
using ConvertStream = int (*)(const char *assets, uint64_t length, uint64_t remaining,
                              void *context, ReadMember read, char *error, size_t capacity);

// Extract into a new, private directory. Throws on malformed or unsupported player data.
void UnpackPlayerData(const std::filesystem::path &bundle, const std::filesystem::path &destination,
                      ConvertStream convert = nullptr);
}
