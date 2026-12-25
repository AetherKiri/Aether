#pragma once

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <removefile.h>
#include <stdio.h>
#include <string.h>
#include <sys/clonefile.h>
#include <sys/stat.h>
#include <unistd.h>
#include <uuid/uuid.h>

namespace aether::ios_saves {

// A developer file transfer can leave intermediate directories owned by
// root, even though the game folder and the individual saves belong to
// mobile. Never chmod the import or redirect writes outside the game.
struct Directory {
    int fd;
    // The system Documents URL can start with /var, a symlink to
    // /private/var. Only trust the system prefix, never a game component.
    explicit Directory(const char *documents)
        : fd(open(documents, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)) {}
    explicit Directory(int parent, const char *name)
        : fd(openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)) {}
    Directory(const Directory &) = delete;
    Directory &operator=(const Directory &) = delete;
    ~Directory() { if (fd >= 0) close(fd); }
};

// Recreate directories as the app user. APFS clones preserve each file's
// data and attributes without allocating a second copy of the save data.
inline bool clone_contents(int source, int target, unsigned depth = 0) {
    if (depth > 64) return false;
    int copy = dup(source);
    if (copy < 0) return false;
    DIR *dir = fdopendir(copy);
    if (!dir) {
        close(copy);
        return false;
    }
    bool ok = false;
    for (;;) {
        errno = 0;
        auto *entry = readdir(dir);
        if (!entry) {
            ok = errno == 0;
            break;
        }
        const char *name = entry->d_name;
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        struct stat st;
        if (fstatat(source, name, &st, AT_SYMLINK_NOFOLLOW)) break;
        if (S_ISREG(st.st_mode)) {
            int file = openat(source, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
            if (file < 0) break;
            struct stat opened;
            bool cloned = !fstat(file, &opened) && opened.st_dev == st.st_dev && opened.st_ino == st.st_ino &&
                          !fclonefileat(file, target, name, CLONE_NOOWNERCOPY);
            close(file);
            if (!cloned) break;
        } else if (S_ISDIR(st.st_mode)) {
            if (mkdirat(target, name, 0700)) break;
            Directory from(source, name), to(target, name);
            if (from.fd < 0 || to.fd < 0 || !clone_contents(from.fd, to.fd, depth + 1)) break;
        } else {
            break;
        }
    }
    closedir(dir);
    return ok;
}

inline bool publish_copy(int parent, const char *name, int source) {
    uuid_t id;
    uuid_generate_random(id);
    char backup[80] = ".aether-save-backup-";
    uuid_unparse_lower(id, backup + strlen(backup));
    if (mkdirat(parent, backup, 0700)) return false;
    Directory stage(parent, backup);
    struct stat original, current;
    if (stage.fd >= 0 && clone_contents(source, stage.fd) &&
        !fstat(source, &original) && !fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) &&
        original.st_dev == current.st_dev && original.st_ino == current.st_ino &&
        !renameatx_np(parent, backup, parent, name, RENAME_SWAP)) {
        // The original now occupies the hidden backup. Its owner may
        // prevent removal, and it must never be treated as a failed stage.
        return true;
    }
    removefileat(parent, backup, nullptr, REMOVEFILE_RECURSIVE);
    return false;
}

inline bool repair(int games, const char *relative_game) {
    if (!relative_game || !*relative_game || *relative_game == '/') return false;
    for (const char *part = relative_game; part; ) {
        size_t len = strcspn(part, "/");
        if (!len || (len == 1 && part[0] == '.') || (len == 2 && !strncmp(part, "..", 2))) return false;
        part = part[len] ? part + len + 1 : nullptr;
    }
    Directory game(games, relative_game);
    if (game.fd < 0) return false;
    Directory saves(game.fd, "savedata");
    if (saves.fd < 0) return false;
    auto blocked = [](int fd) {
        struct stat st;
        return fd >= 0 && !fstat(fd, &st) && st.st_uid == 0 && (st.st_mode & S_IWUSR) &&
               faccessat(fd, ".", W_OK, 0) == -1 && errno == EACCES;
    };
    if (blocked(saves.fd)) return publish_copy(game.fd, "savedata", saves.fd);
    Directory unity(saves.fd, "unity");
    if (blocked(unity.fd)) return publish_copy(saves.fd, "unity", unity.fd);
    return false;
}
} // namespace aether::ios_saves
