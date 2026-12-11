#pragma once

#include <stdio.h>
#include <sys/stat.h>
#include <ft2build.h>
#include FT_FREETYPE_H

#ifdef __cplusplus
extern "C" {
#endif

FILE *xsystem35_windows_fopen(const char *path, const char *mode);
int xsystem35_windows_access(const char *path, int mode);
int xsystem35_windows_stat(const char *path, struct stat *result);
int xsystem35_windows_rename(const char *from, const char *to);
int xsystem35_windows_mkdir_p(const char *path);
void *xsystem35_windows_map_open(const char *path, unsigned long access,
                                unsigned long disposition);
FT_Error xsystem35_windows_new_face(FT_Library library, const char *path,
                                   FT_Long index, FT_Face *face);
const unsigned char *xsystem35_windows_soundfont(int *size);

#ifdef __cplusplus
}
#endif
