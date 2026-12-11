#pragma once

#include "aether/native_host/runtime_session.h"

namespace aether::native_host {

// The Android host needs the same effective backend selected for the legacy
// plugin and font options before the synchronous VM startup begins.
[[gnu::visibility("hidden")]] engine_result_t ConfigureStandaloneRuntime(
    engine_handle_t engine, const LaunchRoute &route, const char *config_root,
    std::string_view app_storage, std::string_view kirikiri_plugin_load_mode,
    const char *managed_library, const char *prior_game_root, const char *bundled_font,
    bool &kirikiri);

} // namespace aether::native_host
