#pragma once

#include "engine_runtime_provider.h"

#include <memory>
#include <vector>

namespace aether::native_host {

engine_runtime_media_host_v1_t *StandaloneProviderMovieHost();

struct ProviderMoviePlayback;

// Optional session context for a provider whose VM has no pause hooks.
class ProviderMovieSession final {
public:
    ProviderMovieSession();
    ~ProviderMovieSession();

    engine_runtime_media_host_v1_t Host();
    void SetPaused(bool paused);

private:
    friend engine_runtime_media_host_v1_t *StandaloneProviderMovieHost();
    static engine_result_t Open(void *context, const char *path, engine_media_handle_t *result);
    static engine_result_t Destroy(void *context, engine_media_handle_t media);
    static engine_result_t SetGamePaused(void *context, engine_media_handle_t media, bool paused);

    bool paused_ = false;
    std::vector<std::unique_ptr<ProviderMoviePlayback>> playbacks_;
};

} // namespace aether::native_host
