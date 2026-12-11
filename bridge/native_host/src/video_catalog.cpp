#include "aether/native_host/video_catalog.h"
#include "aether/game_detection.h"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <iterator>
#include <optional>
#include <string_view>
#include <sys/stat.h>
#include <vector>

#include <nlohmann/json.hpp>

namespace {
namespace fs = std::filesystem;
using nlohmann::json;
using FileMatcher = bool (*)(const fs::path &);

bool is_video(const fs::path &path)
{
    constexpr std::array<std::string_view, 12> extensions{
        ".mp4", ".mkv", ".mov", ".m4v", ".avi", ".webm",
        ".flv", ".ts", ".m2ts", ".mpeg", ".mpg", ".wmv"
    };
    auto extension = path.extension().u8string();
    for (char &character : extension) {
        if (character >= 'A' && character <= 'Z') {
            character += 'a' - 'A';
        }
    }
    std::error_code error;
    return std::find(extensions.begin(), extensions.end(), extension) != extensions.end() &&
        fs::is_regular_file(path, error);
}

bool is_flash(const fs::path &path)
{
    namespace detection = aether::game_detection;
    return detection::InspectFlash(detection::DiskFiles(), path.generic_u8string()).engine == "flash";
}

int64_t modified_at(const fs::path &path)
{
#ifdef _WIN32
    struct _stat64 info{};
    return _wstat64(path.c_str(), &info) == 0 ? info.st_mtime : 0;
#else
    struct stat info{};
    return stat(path.c_str(), &info) == 0 ? info.st_mtime : 0;
#endif
}

bool permitted_child(const fs::path &path)
{
    const auto name = path.u8string();
    return !name.empty() && name.front() != '.' && !path.has_root_path();
}

std::optional<fs::path> resolve(const fs::path &root, const fs::path &relative)
{
    auto path = root;
    if (relative.empty()) {
        return path;
    }
    if (relative.has_root_path()) {
        return std::nullopt;
    }
    for (auto it = relative.begin(); it != relative.end(); ++it) {
        if (!permitted_child(*it)) {
            return std::nullopt;
        }
        path /= *it;
        std::error_code error;
        auto type = fs::symlink_status(path, error);
        if (error) {
            return std::nullopt;
        }
        if (fs::is_symlink(type)) {
            // A file symlink can be a catalog entry. Traversing a directory
            // symlink would escape the imported hierarchy or form a cycle.
            if (std::next(it) != relative.end() || fs::is_directory(path, error) || error) {
                return std::nullopt;
            }
        }
    }
    return path;
}

void append_entry(json &entries, const fs::path &path, const fs::path &root, bool directory)
{
    auto filename = path.filename().u8string();
    if (filename.empty()) {
        filename = path.u8string();
    }
    const auto relative = path == root ? fs::path{} : path.lexically_relative(root);
    json entry{
        {"path", path.generic_u8string()},
        {"relative", relative.generic_u8string()},
        {"name", directory ? filename : path.stem().u8string()},
        {"fileName", filename},
        {"isDirectory", directory}
    };
    if (!directory) {
        entry["modified"] = modified_at(path);
    }
    entries.push_back(std::move(entry));
}

bool scan(json &entries, const fs::path &directory, const fs::path &root, bool recursive, FileMatcher matches)
{
    // Keep the native stack bounded even for deeply nested folders on desktop.
    std::vector<fs::path> pending{directory};
    const fs::directory_iterator end;
    while (!pending.empty()) {
        auto current_directory = std::move(pending.back());
        pending.pop_back();
        std::error_code error;
        fs::directory_iterator it(current_directory, error);
        if (error) {
            if (current_directory == directory) {
                return false;
            }
            continue;
        }
        for (; it != end && !error; it.increment(error)) {
            const auto &path = it->path();
            if (!permitted_child(path.filename())) {
                continue;
            }
            std::error_code status_error;
            if (it->is_directory(status_error)) {
                if (it->is_symlink(status_error) || status_error) {
                    continue;
                }
                if (current_directory == directory) {
                    append_entry(entries, path, root, true);
                }
                if (recursive) {
                    pending.push_back(path);
                }
            } else if (matches(path)) {
                append_entry(entries, path, root, false);
            }
        }
    }
    return true;
}

char *catalog(const char *root_utf8, const char *relative_utf8, aether_video_query query, FileMatcher matches)
{
    if (!root_utf8 || !relative_utf8) {
        return nullptr;
    }
    try {
        auto root = fs::u8path(root_utf8).lexically_normal();
        if (!root.is_absolute()) {
            return nullptr;
        }
        if (root != root.root_path() && !root.has_filename()) {
            root = root.parent_path();
        }
        const auto path = resolve(root, fs::u8path(relative_utf8));
        if (!path) {
            return nullptr;
        }
        std::error_code error;
        const auto status = fs::status(*path, error);
        if (error) {
            return nullptr;
        }
        auto entries = json::array();
        switch (query) {
        case AETHER_VIDEO_INSPECT:
            if (fs::is_directory(status) || matches(*path)) {
                append_entry(entries, *path, root, fs::is_directory(status));
            }
            break;
        case AETHER_VIDEO_LIST:
        case AETHER_VIDEO_SEARCH:
            if (!fs::is_directory(status) || !scan(entries, *path, root, query == AETHER_VIDEO_SEARCH, matches)) {
                return nullptr;
            }
            break;
        default:
            return nullptr;
        }
        const auto encoded = entries.dump(-1, ' ', false, json::error_handler_t::replace);
        auto *result = static_cast<char *>(std::malloc(encoded.size() + 1));
        if (result) {
            std::memcpy(result, encoded.c_str(), encoded.size() + 1);
        }
        return result;
    } catch (...) {
        return nullptr;
    }
}
} // namespace

extern "C" char *aether_video_catalog(const char *root, const char *relative, aether_video_query query)
{
    return catalog(root, relative, query, is_video);
}

extern "C" char *aether_flash_catalog(const char *root, const char *relative, aether_video_query query)
{
    return catalog(root, relative, query, is_flash);
}

extern "C" void aether_video_catalog_free(char *result)
{
    std::free(result);
}
