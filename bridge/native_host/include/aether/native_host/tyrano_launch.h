#pragma once

#ifdef __cplusplus
extern "C" {
#endif

typedef struct aether_tyrano_launch_job aether_tyrano_launch_job;

// Original unpacked-project entry. Release the JSON with aether_tyrano_free_string.
char *aether_tyrano_prepare_launch(const char *game_root, const char *user_root);

aether_tyrano_launch_job *aether_tyrano_launch_job_create(void);
void aether_tyrano_launch_job_destroy(aether_tyrano_launch_job *job);
void aether_tyrano_launch_job_cancel(aether_tyrano_launch_job *job);
// Packed project preparation reports 0–100. Other work reports -1.
int aether_tyrano_launch_job_progress(const aether_tyrano_launch_job *job);

// Resolve the dedicated route, prepare packed resources and open the save
// bank. The caller holds the game-folder grant throughout, and keeps the job
// alive while preparing on a worker and polling or cancelling from the UI.
// Release the JSON result with aether_tyrano_free_string.
char *aether_tyrano_prepare_launch_with_job(aether_tyrano_launch_job *job,
                                           const char *game_root, const char *user_root,
                                           const char *managed_library);

#ifdef __cplusplus
}
#endif
