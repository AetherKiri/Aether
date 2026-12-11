#pragma once

#include "engine_gpu_bridge.h"

namespace aether::native_host {

struct MetalProviderGpuCallbacks {
    const TVPGodotGpuBridgeCallbacks *textures = nullptr;
    const TVPGodotGpuBatchCallbacks *batches = nullptr;
    const TVPGodotGpuFilterCallbacks *fragments = nullptr;
};

// Standalone Apple primitives. The caller owns the provider and must finish
// its GPU work before ending this session. The returned tables have process
// lifetime and are independent of the engine's global Godot registrations.
// Triangle draws accept straight RGBA with source over, additive, Cubism
// multiply and mask writes, screen with additive alpha, or TVP AlphaBlend_HDA_o.
// Clear covers a full texture.
// Masked draws use independent UVs and coverage. The two-source filter
// callback accepts the shared convolution and color-matrix modes.
bool BeginMetalProviderGpu(MetalProviderGpuCallbacks &callbacks);
void EndMetalProviderGpu();

// Install the legacy model callbacks before opening Artemis and remove them
// after its provider has released all model textures.
bool BeginArtemisMetalGpu();
void EndArtemisMetalGpu();

} // namespace aether::native_host
