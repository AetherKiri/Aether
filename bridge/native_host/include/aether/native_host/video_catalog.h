#pragma once

#ifdef __cplusplus
extern "C" {
#endif

typedef enum aether_video_query {
    AETHER_VIDEO_INSPECT,
    AETHER_VIDEO_LIST,
    AETHER_VIDEO_SEARCH
} aether_video_query;

// root is an absolute, caller-authorized UTF-8 path. relative is empty or
// slash-delimited below root. Search adds descendant videos to the immediate
// directory entries. Consumers merge and sort entries from multiple roots.
// Returns an owned UTF-8 JSON array, or NULL for an invalid or inaccessible
// location. Each entry includes path, relative, name, fileName, isDirectory,
// and (for files) a Unix modified time in seconds.
char *aether_video_catalog(const char *root, const char *relative, aether_video_query query);

// The same catalog operations for the dedicated Flash library. Uses the
// shared Flash detector. Both catalog functions use aether_video_catalog_free.
char *aether_flash_catalog(const char *root, const char *relative, aether_video_query query);
void aether_video_catalog_free(char *result);

#ifdef __cplusplus
}
#endif
