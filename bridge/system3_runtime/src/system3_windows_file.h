#pragma once

#include <cstdio>
#include <cstring>
#include <filesystem>
#include <io.h>
#include <string>
#include <sys/stat.h>

static inline FILE *system3_windows_fopen(const char *path, const char *mode)
{
    const std::wstring wide_mode(mode, mode + std::strlen(mode));
    return _wfopen(std::filesystem::u8path(path).c_str(), wide_mode.c_str());
}

static inline int system3_windows_stat(const char *path, struct stat *result)
{
    FILE *file = system3_windows_fopen(path, "rb");
    if (!file) {
        return -1;
    }
    const int status = fstat(_fileno(file), result);
    fclose(file);
    return status;
}
