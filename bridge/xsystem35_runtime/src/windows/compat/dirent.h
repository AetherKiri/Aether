#pragma once

typedef struct xsystem35_windows_dir DIR;

struct dirent {
    char d_name[1024];
};

#ifdef __cplusplus
extern "C" {
#endif
DIR *xsystem35_windows_opendir(const char *path);
struct dirent *xsystem35_windows_readdir(DIR *directory);
int xsystem35_windows_closedir(DIR *directory);
#ifdef __cplusplus
}
#endif
