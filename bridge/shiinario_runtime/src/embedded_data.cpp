#include "embedded_data.h"
#include "utf8_path.h"

#include <miniz.h>

#include <fstream>
#include <mutex>
#include <stdexcept>
#include <string>
#include <vector>

namespace aether::shiinario {
namespace {

namespace fs = std::filesystem;

void WriteFileAtomic(const fs::path &target, const uint8_t *data, size_t size) {
    std::error_code ec;
    fs::create_directories(target.parent_path(), ec);
    if (ec) {
        throw std::runtime_error("Failed to create ShiinaRio data directory: " + PathToUtf8(target.parent_path()));
    }
    const auto tmp = PathFromUtf8(PathToUtf8(target) + ".tmp." + std::to_string(reinterpret_cast<uintptr_t>(&size)));
    {
        std::ofstream out(tmp, std::ios::binary | std::ios::trunc);
        if (!out) {
            throw std::runtime_error("Failed to write ShiinaRio data file: " + PathToUtf8(target));
        }
        out.write(reinterpret_cast<const char *>(data), static_cast<std::streamsize>(size));
        out.flush();
        if (!out) {
            throw std::runtime_error("Failed to flush ShiinaRio data file: " + PathToUtf8(target));
        }
    }
    ec.clear();
    fs::rename(tmp, target, ec);
    if (ec) {
        std::error_code remove_ec;
        fs::remove(target, remove_ec);
        ec.clear();
        fs::rename(tmp, target, ec);
        if (ec) {
            fs::remove(tmp, remove_ec);
            throw std::runtime_error("Failed to finalize ShiinaRio data file: " + PathToUtf8(target));
        }
    }
}

bool FileMatchesSize(const fs::path &path, uint32_t expected_size) {
    std::error_code ec;
    if (!fs::is_regular_file(path, ec)) return false;
    const auto actual = fs::file_size(path, ec);
    return !ec && actual == expected_size;
}

} // namespace

fs::path MaterializeEmbeddedData(const fs::path &base_dir) {
    static std::mutex mutex;
    std::lock_guard<std::mutex> lock(mutex);

    size_t count = 0;
    const auto *files = GetEmbeddedDataFiles(&count);
    if (!files || count == 0) {
        throw std::runtime_error("ShiinaRio embedded data table is empty");
    }

    fs::path root = base_dir;
    if (root.empty()) {
        std::error_code ec;
        root = fs::temp_directory_path(ec);
        if (ec || root.empty()) {
            throw std::runtime_error("No writable directory available for ShiinaRio data tables");
        }
    }
    const fs::path data_dir = root / "shiinario-data" / GetEmbeddedDataFingerprint();
    std::error_code ec;
    fs::create_directories(data_dir, ec);
    if (ec) {
        throw std::runtime_error("Failed to create ShiinaRio data root: " + PathToUtf8(data_dir));
    }

    std::vector<uint8_t> decoded;
    for (size_t i = 0; i < count; ++i) {
        const auto &entry = files[i];
        const fs::path target = data_dir / PathFromUtf8(entry.relative_path);
        if (FileMatchesSize(target, entry.raw_size)) {
            continue;
        }
        decoded.resize(entry.raw_size);
        mz_ulong dest_len = entry.raw_size;
        const int status = mz_uncompress(
            decoded.data(), &dest_len,
            entry.compressed_data, static_cast<mz_ulong>(entry.compressed_size));
        if (status != MZ_OK || dest_len != entry.raw_size) {
            throw std::runtime_error(std::string("Failed to decompress ShiinaRio data file: ") + entry.relative_path);
        }
        WriteFileAtomic(target, decoded.data(), decoded.size());
    }
    return data_dir;
}

} // namespace aether::shiinario
