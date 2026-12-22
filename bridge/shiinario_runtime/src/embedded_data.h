#pragma once

#include <cstddef>
#include <cstdint>
#include <filesystem>

namespace aether::shiinario {

struct EmbeddedDataFile {
    const char *relative_path;
    uint32_t raw_size;
    uint32_t compressed_size;
    const uint8_t *compressed_data;
};

const EmbeddedDataFile *GetEmbeddedDataFiles(size_t *out_count);
const char *GetEmbeddedDataFingerprint();

// Materializes Formats.Json and ScnOps/*.tsv into base_dir/shiinario-data/<fingerprint>
// (or a process-safe temp directory when base_dir is empty) and returns that directory.
std::filesystem::path MaterializeEmbeddedData(const std::filesystem::path &base_dir);

} // namespace aether::shiinario
