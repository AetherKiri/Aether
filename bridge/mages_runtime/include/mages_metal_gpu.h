#pragma once

#include "impacto_host_gpu.h"

namespace aetherkiri::mages {

// The callbacks can run on Impacto's engine thread or the host reader thread.
// Returns null when macOS cannot load the embedded Metal shaders.
const impacto_host_gpu_callbacks_t *MetalGpuCallbacks();

}  // namespace aetherkiri::mages
