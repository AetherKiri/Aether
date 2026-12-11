#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_archive_job aether_archive_job;

// Create a job for a single inspect or extract. Only progress and cancel may
// run concurrently with the operation. Destroy the job after it has returned.
aether_archive_job *aether_archive_job_create(void);
void aether_archive_job_destroy(aether_archive_job *job);
int32_t aether_archive_job_progress(const aether_archive_job *job); // -1 or 0–1000
void aether_archive_job_cancel(aether_archive_job *job);

// Returns an owned UTF-8 JSON result, or NULL if a result could not be created.
// The default import uses the same smart layout and keep policy as Godot.
char *aether_archive_job_inspect(aether_archive_job *job, const char *path, const char *password);
char *aether_archive_job_extract(aether_archive_job *job, const char *path,
                                 const char *library, const char *password);
// Extract into an existing, authorized directory. Layout is direct or strip
// and conflict is keep, skip, stop or replace. A published file gamePath also
// includes its directFile basename. Inspect reports whether strip is possible.
char *aether_archive_job_extract_to(aether_archive_job *job, const char *path,
                                   const char *destination, const char *password,
                                   const char *layout, const char *conflict);
void aether_archive_free_result(char *result);

#ifdef __cplusplus
}
#endif
