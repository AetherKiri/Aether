/* Win32 CRT paths are UTF-16. Preserve the embedded VM's path resolver. */
#pragma once

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "embedded_symbols.h"
#include "embedded.h"
#include "windows_dialog.h"
#include "windows_io.h"
#include <dirent.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>
#include <SDL_mixer.h>

/* The VM uses the same name for its 0x2b input code. */
#undef KEY_EXECUTE

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

#ifdef _MSC_VER
#define strdup _strdup
#endif

#define fopen xsystem35_windows_fopen
#define opendir xsystem35_windows_opendir
#define readdir xsystem35_windows_readdir
#define closedir xsystem35_windows_closedir
#define access xsystem35_windows_access
#define stat(path, result) xsystem35_windows_stat(path, result)
#define rename xsystem35_windows_rename
#define Mix_LoadMUS(path) Mix_LoadMUS(xsystem35_host_path(path, 0))
#define SDL_RWFromFile(path, mode) SDL_RWFromFile(xsystem35_host_path(path, (mode)[0] != 'r'), mode)
#define FT_New_Face xsystem35_windows_new_face
