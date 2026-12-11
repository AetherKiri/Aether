#include "aether/native_host/game_cover.h"

#include "aether/game_detection.h"
#include "path_utils.h"

#if defined(__APPLE__) || defined(__linux__)
#include "archive_publish.h"
#endif

#include <nlohmann/json.hpp>

#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <mutex>

namespace aether::native_host {
namespace {

namespace fs = std::filesystem;
namespace files = aether::game_detection;
using files::paths::Extension;
using files::paths::Join;
using files::paths::Trim;
using Json = nlohmann::json;

constexpr auto kConfigFile = "aether_config.json";
constexpr size_t kMaxConfigBytes = 1024 * 1024;
constexpr std::string_view kExtensions[] = {"png", "webp", "jpg", "jpeg"};
constexpr std::string_view kCoverNames[] = {
    "cover", "cover_image", "封面", "封面图", "封面圖片", "表紙", "カバー", "표지", "커버",
    "background", "background_image", "背景", "背景图", "背景圖片", "壁紙", "배경", "배경화면",
};

std::mutex configuration_mutex;

std::string GameRoot(const std::string &path) {
    const auto &disk = files::DiskFiles();
    if (disk.DirectoryExists(path)) return path;
    if (disk.FileExists(path)) return files::paths::Parent(path);
    return {};
}

bool CoverPathIsRelative(std::string_view relative) {
    if (relative.empty()) return true;
    if (relative.front() == '/' || relative.find_first_of(":\\") != relative.npos ||
        relative.find('\0') != relative.npos) {
        return false;
    }
    for (const auto &part : fs::u8path(relative)) {
        if (part == "..") return false;
    }
    return true;
}

GameCoverStatus ReadConfig(const fs::path &path, Json &document) {
    document = Json::object();
    std::error_code error;
    const auto size = fs::file_size(path, error);
    if (error == std::errc::no_such_file_or_directory) return GameCoverStatus::Ok;
    if (error) return GameCoverStatus::FileError;
    if (size > kMaxConfigBytes) return GameCoverStatus::InvalidConfig;

    std::ifstream file(path, std::ios::binary);
    if (!file) return GameCoverStatus::FileError;
    std::string text(size, '\0');
    if (!file.read(text.data(), static_cast<std::streamsize>(size))) return GameCoverStatus::FileError;
    document = Json::parse(text, nullptr, false);
    if (!document.is_object() || (document.contains("rendering") && !document["rendering"].is_object())) {
        return GameCoverStatus::InvalidConfig;
    }
    if (document.contains("cover")) {
        const auto &cover = document["cover"];
        if (!cover.is_object() || !cover.contains("path") || !cover["path"].is_string() ||
            !CoverPathIsRelative(cover["path"].get_ref<const std::string &>())) {
            return GameCoverStatus::InvalidConfig;
        }
    }
    return GameCoverStatus::Ok;
}

std::string DiscoverCover(const std::string &root) {
    const auto &disk = files::DiskFiles();
    std::string best_name;
    auto best_score = std::size(kCoverNames) * std::size(kExtensions);
    for (const auto &entry : disk.List(root, false)) {
        if (entry.directory) continue;
        const auto ext = disk.Lower(Extension(entry.name));
        const auto ext_priority = std::find(std::begin(kExtensions), std::end(kExtensions), ext);
        if (ext_priority == std::end(kExtensions)) continue;

        const auto dot = entry.name.find_last_of('.');
        const auto base = disk.Lower(Trim(std::string_view(entry.name).substr(0, dot)));
        const auto name_priority = std::find(std::begin(kCoverNames), std::end(kCoverNames), base);
        if (name_priority == std::end(kCoverNames)) continue;
        const auto score = (name_priority - std::begin(kCoverNames)) * std::size(kExtensions) +
            (ext_priority - std::begin(kExtensions));
        if (score < best_score || (score == best_score && entry.name < best_name)) {
            best_name = entry.name;
            best_score = score;
        }
    }
    return best_name.empty() ? "" : Join(root, best_name);
}

class StagedCoverWrite {
public:
    explicit StagedCoverWrite(const fs::path &root) {
        static std::atomic<uint64_t> next{0};
        for (int attempt = 0; attempt < 32; ++attempt) {
            auto candidate = root / (".aether-cover-stage-" + std::to_string(next++));
            std::error_code error;
            if (fs::create_directory(candidate, error)) {
                directory_ = std::move(candidate);
                break;
            }
            if (error && error != std::errc::file_exists) break;
        }
    }

    ~StagedCoverWrite() {
        if (directory_.empty()) return;
        std::error_code error;
        fs::remove(file(), error);
        fs::remove(directory_, error);
    }

    fs::path file() const { return directory_ / "data"; }

    bool Write(std::string_view data) const {
        if (directory_.empty()) return false;
        std::ofstream output(file(), std::ios::binary);
        output.write(data.data(), static_cast<std::streamsize>(data.size()));
        output.close();
        return static_cast<bool>(output);
    }

private:
    fs::path directory_;
};

bool PublishImage(const fs::path &root, const fs::path &destination, std::string_view png) {
    // Publish the complete image without replacing an unrelated file that
    // happens to have the same name.
    StagedCoverWrite staged(root);
    if (!staged.Write(png)) return false;
    std::error_code error;
#if defined(__APPLE__) || defined(__linux__)
    if (aether_archive_rename_exclusive(AT_FDCWD, staged.file().c_str(), AT_FDCWD, destination.c_str()) == 0) {
        return true;
    }
    error.assign(errno, std::generic_category());
#else
    fs::create_hard_link(staged.file(), destination, error);
    if (!error) return true;
#endif
    if (error != std::errc::file_exists || fs::file_size(destination, error) != png.size() || error) {
        return false;
    }
    std::ifstream existing(destination, std::ios::binary);
    return existing && std::equal(png.begin(), png.end(), std::istreambuf_iterator<char>(existing), {});
}

GameCoverStatus UpdateCover(const std::string &game_path, std::string_view png, std::string_view digest) {
    const auto game_root = GameRoot(game_path);
    if (game_root.empty()) return GameCoverStatus::FileError;
    std::lock_guard<std::mutex> lock(configuration_mutex);
    const auto root = fs::u8path(game_root);
    const auto config = root / kConfigFile;
    Json document;
    const auto status = ReadConfig(config, document);
    if (status != GameCoverStatus::Ok) return status;

    const auto relative = png.empty() ? "" : "aether-cover-" + std::string(digest) + ".png";
    if (!relative.empty() && !PublishImage(root, root / relative, png)) return GameCoverStatus::FileError;

    auto &cover = document["cover"];
    cover["path"] = relative;
    cover["source"] = relative.empty() ? "" : "local";
    cover["vndb_id"] = "";
    StagedCoverWrite staged(root);
    if (!staged.Write(document.dump(2) + "\n")) return GameCoverStatus::FileError;
    std::error_code error;
    fs::rename(staged.file(), config, error);
    return error ? GameCoverStatus::FileError : GameCoverStatus::Ok;
}

} // namespace

GameCover FindGameCover(const std::string &game_path) {
    const auto root = GameRoot(game_path);
    if (root.empty()) return {GameCoverStatus::FileError, {}};
    Json document;
    const auto status = ReadConfig(fs::u8path(root) / kConfigFile, document);
    if (status == GameCoverStatus::Ok && document.contains("cover")) {
        const auto &relative = document["cover"]["path"].get_ref<const std::string &>();
        return {status, relative.empty() ? "" : Join(root, relative)};
    }
    return {status, DiscoverCover(root)};
}

const char *GameCoverStatusName(GameCoverStatus status) {
    switch (status) {
        case GameCoverStatus::Ok: return "";
        case GameCoverStatus::InvalidConfig: return "invalid_cover_config";
        case GameCoverStatus::InvalidImage: return "invalid_cover_image";
        case GameCoverStatus::FileError: return "cover_file_error";
    }
    return "cover_file_error";
}

GameCoverStatus ClearGameCover(const std::string &game_path) {
    return UpdateCover(game_path, {}, {});
}

GameCoverStatus SaveGameCover(const std::string &game_path, std::string_view png, std::string_view digest_prefix) {
    constexpr std::string_view signature("\x89PNG\r\n\x1a\n", 8);
    if (png.substr(0, signature.size()) != signature || digest_prefix.size() != 16 ||
        digest_prefix.find_first_not_of("0123456789abcdef") != digest_prefix.npos) {
        return GameCoverStatus::InvalidImage;
    }
    return UpdateCover(game_path, png, digest_prefix);
}

} // namespace aether::native_host
