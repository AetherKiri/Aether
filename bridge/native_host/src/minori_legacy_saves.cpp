#include "aether/native_host/save_exchange.h"
#include "aether/native_host/save_archive.h"

#include <nlohmann/json.hpp>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstdio>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <memory>
#include <random>
#include <sys/stat.h>
#include <unistd.h>

namespace {
using aether::native_host::SaveArchiveResult;
namespace fs = std::filesystem;
constexpr int kDirectory = O_RDONLY | O_CLOEXEC | O_DIRECTORY | O_NOFOLLOW;
constexpr char kMagic[] = "MINORISV";
constexpr char kMarker[] = ".aether-local-bank-v1";

struct Directory {
    explicit Directory(int fd) : fd(fd) {}
    ~Directory() {
        if (fd >= 0) close(fd);
    }
    Directory(const Directory &) = delete;
    Directory &operator=(const Directory &) = delete;
    int fd;
};

using File = std::unique_ptr<FILE, decltype(&std::fclose)>;
struct LegacyFile {
    std::string name;
    File input;
    bool slot;
};

std::string SelectFile(int directory, const std::string &name, bool slot, std::vector<LegacyFile> &selected) {
    struct stat status{};
    if (fstatat(directory, name.c_str(), &status, AT_SYMLINK_NOFOLLOW) != 0) {
        return errno == ENOENT ? "" : "write_failed";
    }
    if (!S_ISREG(status.st_mode)) return {};
    const int fd = openat(directory, name.c_str(), O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return errno == ENOENT || errno == ELOOP ? "" : "write_failed";
    File input(fdopen(fd, "rb"), std::fclose);
    if (!input) {
        close(fd);
        return "write_failed";
    }
    if (fstat(fd, &status) != 0) return "write_failed";
    if (!S_ISREG(status.st_mode)) return {};
    if (slot) {
        char header[sizeof(kMagic) - 1];
        const auto size = std::fread(header, 1, sizeof(header), input.get());
        if (std::ferror(input.get())) return "write_failed";
        if (size != sizeof(header) || std::memcmp(header, kMagic, size) != 0) return {};
    }
    selected.push_back({name, std::move(input), slot});
    return {};
}

bool CopyFile(int directory, const LegacyFile &file) {
    const int fd = openat(directory, file.name.c_str(), O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (fd < 0) return false;
    File output(fdopen(fd, "wb"), std::fclose);
    if (!output) {
        close(fd);
        return false;
    }
    if (file.slot && std::fwrite(kMagic, 1, sizeof(kMagic) - 1, output.get()) != sizeof(kMagic) - 1) return false;
    std::array<char, 16384> buffer;
    while (auto size = std::fread(buffer.data(), 1, buffer.size(), file.input.get())) {
        if (std::fwrite(buffer.data(), 1, size, output.get()) != size) return false;
    }
    return !std::ferror(file.input.get()) && std::fclose(output.release()) == 0;
}

// Every path inside the private stage belongs to the fixed Minori file list.
// Keep directory descriptors open through publication and cleanup.
struct Stage {
    int parent;
    std::string name;
    Directory root;
    Directory slots;
    const std::vector<LegacyFile> &files;

    ~Stage() {
        if (name.empty()) return;
        if (slots.fd >= 0) {
            for (const auto &file : files) {
                if (file.slot) unlinkat(slots.fd, file.name.c_str(), 0);
            }
        }
        if (root.fd >= 0) {
            unlinkat(root.fd, "save", AT_REMOVEDIR);
            unlinkat(root.fd, "system.dat", 0);
            unlinkat(root.fd, kMarker, 0);
        }
        unlinkat(parent, name.c_str(), AT_REMOVEDIR);
    }
};

fs::path AuthorizedPath(const char *value) {
    if (!value) return {};
    fs::path path = fs::u8path(value);
    if (!path.is_absolute() || std::find(path.begin(), path.end(), "..") != path.end()) return {};
    path = path.lexically_normal();
    return !path.has_filename() && path.has_relative_path() ? path.parent_path() : path;
}

SaveArchiveResult Recover(const char *game_path, const char *legacy_root) {
    auto game = AuthorizedPath(game_path);
    const auto source = AuthorizedPath(legacy_root);
    if (game.empty() || source.empty()) return {"unsafe_path"};
    struct stat status{};
    if (lstat(game.c_str(), &status) != 0) return {"unsafe_path"};
    if (S_ISREG(status.st_mode)) game = game.parent_path();
    const Directory target(open(game.c_str(), kDirectory));
    const Directory legacy(open(source.c_str(), kDirectory));
    if (target.fd < 0 || legacy.fd < 0) return {"unsafe_path"};
    const Directory slots(openat(legacy.fd, "save", kDirectory));
    if (slots.fd < 0) return {errno == ENOENT ? "no_saves" : "unsafe_path"};

    std::vector<LegacyFile> files;
    for (int slot = 1; slot <= 10; ++slot) {
        const auto name = std::string(slot == 10 ? "slot-" : "slot-0") + std::to_string(slot) + ".sav";
        const auto error = SelectFile(slots.fd, name, true, files);
        if (!error.empty()) return {error};
    }
    if (files.empty()) return {"no_saves"};
    if (auto error = SelectFile(legacy.fd, "system.dat", false, files); !error.empty()) return {error};

    if (mkdirat(target.fd, "savedata", 0700) != 0 && errno != EEXIST) return {"write_failed"};
    const Directory savedata(openat(target.fd, "savedata", kDirectory));
    if (savedata.fd < 0) return {"unsafe_path"};
    const int existing = openat(savedata.fd, "minori", kDirectory);
    if (existing >= 0) {
        std::unique_ptr<DIR, decltype(&closedir)> directory(fdopendir(existing), closedir);
        if (!directory) {
            close(existing);
            return {"write_failed"};
        }
        errno = 0;
        while (auto *entry = readdir(directory.get())) {
            if (std::strcmp(entry->d_name, ".") && std::strcmp(entry->d_name, "..")) return {"target_not_empty"};
        }
        if (errno) return {"write_failed"};
    } else if (errno != ENOENT) {
        return {errno == ELOOP || errno == ENOTDIR ? "unsafe_path" : "write_failed"};
    }

    std::random_device random;
    auto name = ".aether-save-stage-" + std::to_string(random()) + "-" + std::to_string(random());
    if (mkdirat(savedata.fd, name.c_str(), 0700) != 0) return {"write_failed"};
    const int staged = openat(savedata.fd, name.c_str(), kDirectory);
    Stage stage{savedata.fd, std::move(name), Directory(staged), Directory(-1), files};
    if (stage.root.fd < 0 || mkdirat(stage.root.fd, "save", 0700) != 0) return {"write_failed"};
    stage.slots.fd = openat(stage.root.fd, "save", kDirectory);
    if (stage.slots.fd < 0) return {"write_failed"};
    for (const auto &file : files) {
        if (!CopyFile(file.slot ? stage.slots.fd : stage.root.fd, file)) return {"write_failed"};
    }
    const int marker = openat(stage.root.fd, kMarker, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
    if (marker < 0) return {"write_failed"};
    constexpr char contents[] = "Aether game-local save bank 1\n";
    const auto written = write(marker, contents, sizeof(contents) - 1);
    if (close(marker) != 0 || written != sizeof(contents) - 1) return {"write_failed"};

    // renameat installs the whole directory atomically and refuses to replace
    // a directory containing any entry, including a newly written save.
    if (renameat(savedata.fd, stage.name.c_str(), savedata.fd, "minori") != 0) {
        if (errno == EEXIST || errno == ENOTEMPTY) return {"target_not_empty"};
        if (errno == ENOTDIR || errno == EISDIR) return {"unsafe_path"};
        return {"write_failed"};
    }
    stage.name.clear();
    return {{}, files.size()};
}
} // namespace

char *aether_recover_minori_legacy_saves(const char *game_path, const char *legacy_root) {
    try {
        const auto result = Recover(game_path, legacy_root);
        return strdup(nlohmann::json{{"error", result.error}, {"count", result.count}}.dump().c_str());
    } catch (...) {
        return strdup(R"({"error":"write_failed","count":0})");
    }
}
