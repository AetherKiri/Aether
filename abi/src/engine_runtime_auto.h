#pragma once

#include "engine_api.h"

// Host-internal query for the provider an automatic launch would choose.
// Probes the registry without creating a session or editing the launch path.
extern "C" ENGINE_API_EXPORT bool aetherkiri_auto_runtime_matches(
    const char* launch_path_utf8, const char* runtime_id);
