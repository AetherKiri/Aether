#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "windows_io.h"
#include "compat/dirent.h"

#include <SDL.h>
#include <windows.h>
#include <cerrno>
#include <climits>
#include <cstring>
#include <filesystem>
#include <io.h>
#include <memory>
#include <new>

extern "C" const char *xsystem35_host_path(const char *path, int write);

namespace {
namespace fs = std::filesystem;

fs::path Resolve(const char *path, bool write = false) {
    const auto *resolved = path && *path ? xsystem35_host_path(path, write) : nullptr;
    return resolved ? fs::u8path(resolved) : fs::path{};
}
} // namespace

extern "C" FILE *xsystem35_windows_fopen(const char *path, const char *mode) {
    try {
        const bool write = mode[0] != 'r' || std::strchr(mode, '+');
        const std::wstring wide_mode(mode, mode + std::strlen(mode));
        const auto filename = Resolve(path, write);
        return filename.empty() ? nullptr : _wfopen(filename.c_str(), wide_mode.c_str());
    } catch (...) {
        errno = EINVAL;
        return nullptr;
    }
}

extern "C" int xsystem35_windows_access(const char *path, int mode) {
    try {
        return _waccess(Resolve(path).c_str(), mode);
    } catch (...) {
        errno = EINVAL;
        return -1;
    }
}

extern "C" int xsystem35_windows_stat(const char *path, struct stat *result) {
    auto file = std::unique_ptr<FILE, decltype(&fclose)>(
        xsystem35_windows_fopen(path, "rb"), fclose);
    return file ? fstat(_fileno(file.get()), result) : -1;
}

extern "C" int xsystem35_windows_rename(const char *from, const char *to) {
    try {
        const auto previous = Resolve(from, true);
        const auto next = Resolve(to, true);
        return _wrename(previous.c_str(), next.c_str());
    } catch (...) {
        errno = EINVAL;
        return -1;
    }
}

extern "C" int xsystem35_windows_mkdir_p(const char *path) {
    try {
        std::error_code error;
        fs::create_directories(Resolve(path, true), error);
        if (!error) return 0;
        errno = EACCES;
    } catch (...) {
        errno = EINVAL;
    }
    return -1;
}

struct xsystem35_windows_dir {
    fs::directory_iterator current;
    dirent entry{};
};

extern "C" DIR *xsystem35_windows_opendir(const char *path) {
    try {
        auto directory = std::make_unique<DIR>();
        directory->current = fs::directory_iterator(Resolve(path));
        return directory.release();
    } catch (...) {
        errno = ENOENT;
        return nullptr;
    }
}

extern "C" struct dirent *xsystem35_windows_readdir(DIR *directory) {
    try {
        if (directory->current == fs::directory_iterator{}) return nullptr;
        const auto name = directory->current->path().filename().u8string();
        ++directory->current;
        if (name.size() >= sizeof(directory->entry.d_name)) {
            errno = ENAMETOOLONG;
            return nullptr;
        }
        std::memcpy(directory->entry.d_name, name.c_str(), name.size() + 1);
        return &directory->entry;
    } catch (...) {
        errno = EIO;
        return nullptr;
    }
}

extern "C" int xsystem35_windows_closedir(DIR *directory) {
    delete directory;
    return 0;
}

extern "C" void *xsystem35_windows_map_open(const char *path, unsigned long access,
                                            unsigned long disposition) {
    try {
        return CreateFileW(Resolve(path, (access & GENERIC_WRITE) != 0).c_str(),
                           access, FILE_SHARE_READ, nullptr, disposition,
                           FILE_ATTRIBUTE_NORMAL | FILE_FLAG_RANDOM_ACCESS, nullptr);
    } catch (...) {
        return INVALID_HANDLE_VALUE;
    }
}

extern "C" FT_Error xsystem35_windows_new_face(FT_Library library, const char *path,
                                               FT_Long index, FT_Face *face) {
    auto *file = SDL_RWFromFile(xsystem35_host_path(path, 0), "rb");
    if (!file) return FT_Err_Cannot_Open_Resource;
    const auto bytes = SDL_RWsize(file);
    if (bytes <= 0 || bytes > ULONG_MAX) {
        SDL_RWclose(file);
        return FT_Err_Invalid_Stream_Operation;
    }
    auto *stream = new (std::nothrow) FT_StreamRec{};
    if (!stream) {
        SDL_RWclose(file);
        return FT_Err_Out_Of_Memory;
    }
    stream->size = static_cast<unsigned long>(bytes);
    stream->descriptor.pointer = file;
    stream->read = [](FT_Stream stream, unsigned long offset, unsigned char *buffer,
                      unsigned long count) {
        auto *input = static_cast<SDL_RWops *>(stream->descriptor.pointer);
        if (offset > stream->size || SDL_RWseek(input, offset, RW_SEEK_SET) < 0) {
            return count ? 0UL : 1UL;
        }
        return count ? static_cast<unsigned long>(SDL_RWread(input, buffer, 1, count)) : 0UL;
    };
    stream->close = [](FT_Stream stream) {
        SDL_RWclose(static_cast<SDL_RWops *>(stream->descriptor.pointer));
        delete stream;
    };
    FT_Open_Args arguments{};
    arguments.flags = FT_OPEN_STREAM;
    arguments.stream = stream;
    return FT_Open_Face(library, &arguments, index, face);
}

extern "C" const unsigned char *xsystem35_windows_soundfont(int *size) {
    HMODULE module = nullptr;
    if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                               GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                           reinterpret_cast<LPCWSTR>(&xsystem35_windows_soundfont),
                           &module)) return nullptr;
    const auto resource = FindResourceW(module, L"XSYSTEM35_GM_BANK", MAKEINTRESOURCEW(10));
    if (!resource) return nullptr;
    const DWORD bytes = SizeofResource(module, resource);
    if (!bytes || bytes > INT_MAX) return nullptr;
    *size = static_cast<int>(bytes);
    return static_cast<const unsigned char *>(LockResource(LoadResource(module, resource)));
}
