#pragma once

#include "aether/native_host/runtime_playback.h"

namespace aether::native_host {

// The Android owner thread opens the default route synchronously. Inspect the
// open provider before attaching the platform UI to a deferred runtime route.
bool AndroidPlaybackUsesArtemis(const aether_runtime_playback *player);

} // namespace aether::native_host
