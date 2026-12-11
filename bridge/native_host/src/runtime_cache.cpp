#include "aether/native_host/runtime_cache.h"

#include <filesystem>
#include <string_view>
#include <limits>
#include <system_error>

namespace {
namespace fs = std::filesystem;

fs::file_status CacheStatus(const fs::path &root, std::error_code &error) {
    const auto status = fs::symlink_status(root, error);
    if (error == std::errc::no_such_file_or_directory) error.clear();
    return status;
}

fs::path CacheRoot(const char *app_storage) {
    return app_storage && *app_storage ? fs::u8path(app_storage) / "cache" : fs::path{};
}

bool SafeDirectoryOrMissing(const fs::path &directory) {
    std::error_code error;
    const auto status = CacheStatus(directory, error);
    return !error && (fs::is_directory(status) || status.type() == fs::file_type::not_found);
}

std::string CacheKey(std::string_view identity) {
    uint64_t hash = 14695981039346656037ull;
    for (unsigned char byte : identity) {
        hash = (hash ^ byte) * 1099511628211ull;
    }
    constexpr std::string_view hex = "0123456789abcdef";
    std::string value(16, '0');
    for (auto digit = value.rbegin(); digit != value.rend(); ++digit) {
        *digit = hex[hash & 15];
        hash >>= 4;
    }
    return value;
}

fs::path GameCache(const char *app_storage, const char *game_path, const char *managed_library) {
    const auto root = CacheRoot(app_storage);
    if (root.empty() || !game_path || !*game_path) return {};
    const auto location = fs::u8path(game_path);
    if (!location.is_absolute()) return {};
    const auto parent = root / "games";
    if (!SafeDirectoryOrMissing(root) || !SafeDirectoryOrMissing(parent)) return {};

    const auto game = fs::weakly_canonical(location);
    std::string identity = "external:" + game.generic_u8string();
    if (managed_library && *managed_library) {
        const auto library = fs::weakly_canonical(fs::u8path(managed_library));
        const auto relative = game.lexically_relative(library);
        if (!relative.empty() && relative != "." && *relative.begin() != "..") {
            identity = "managed:" + relative.generic_u8string();
        }
    }
    return parent / CacheKey(identity);
}

bool Measure(const fs::path &root, int64_t *bytes) {
    if (root.empty() || !bytes) return false;
    *bytes = 0;
    std::error_code error;
    const auto status = CacheStatus(root, error);
    if (error) return false;
    if (status.type() == fs::file_type::not_found) return true;
    if (!fs::is_directory(status)) return false;

    uintmax_t total = 0;
    const fs::recursive_directory_iterator end;
    for (fs::recursive_directory_iterator entry(root, error); !error && entry != end; entry.increment(error)) {
        const auto entry_status = entry->symlink_status(error);
        if (error) return false;
        if (!fs::is_regular_file(entry_status)) continue;
        const auto size = entry->file_size(error);
        if (error || size > static_cast<uintmax_t>(std::numeric_limits<int64_t>::max()) - total) return false;
        total += size;
    }
    if (error) return false;
    *bytes = static_cast<int64_t>(total);
    return true;
}

bool Clear(const fs::path &root) {
    if (root.empty()) return false;
    std::error_code error;
    const auto status = CacheStatus(root, error);
    if (error) return false;
    if (status.type() == fs::file_type::not_found) return true;
    if (!fs::is_directory(status)) return false;
    // remove_all removes links as entries without descending into their targets.
    fs::remove_all(root, error);
    return !error;
}
} // namespace

bool aether_runtime_cache_measure(const char *app_storage, int64_t *bytes) {
    try {
        return Measure(CacheRoot(app_storage), bytes);
    } catch (...) {
        return false;
    }
}

bool aether_runtime_cache_clear(const char *app_storage) {
    try {
        return Clear(CacheRoot(app_storage));
    } catch (...) {
        return false;
    }
}

bool aether_runtime_cache_measure_game(const char *app_storage, const char *game_path,
                                       const char *managed_library, int64_t *bytes) {
    try {
        return Measure(GameCache(app_storage, game_path, managed_library), bytes);
    } catch (...) {
        return false;
    }
}

bool aether_runtime_cache_clear_game(const char *app_storage, const char *game_path,
                                     const char *managed_library) {
    try {
        return Clear(GameCache(app_storage, game_path, managed_library));
    } catch (...) {
        return false;
    }
}

std::string aether::native_host::PrepareRuntimeGameCache(const char *app_storage, const char *game_path,
                                                         const char *managed_library) {
    try {
        const auto cache = GameCache(app_storage, game_path, managed_library);
        if (cache.empty() || !SafeDirectoryOrMissing(cache)) return {};
        std::error_code error;
        fs::create_directories(cache, error);
        return !error ? cache.u8string() : std::string{};
    } catch (...) {
        return {};
    }
}
