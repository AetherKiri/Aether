#pragma once

#include "engine_gpu_bridge.h"

#if defined(__APPLE__)
#include "aether/native_host/frame_output.h"
#include "engine_api.h"
#include <CoreVideo/CoreVideo.h>
#endif

namespace aether::native_host {

struct GameFrameEnhancementSettings;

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

#if defined(__APPLE__)
uint64_t ArtemisMetalFrameTexture(engine_handle_t engine, const engine_frame_desc_t &frame);
bool PresentArtemisMetalFrame(uint64_t texture, CVPixelBufferRef destination, aether_frame_output_plan plan);
void SetArtemisMetalFrameEnhancement(const GameFrameEnhancementSettings &settings);
bool ArtemisMetalFrameEnhancementActive();
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
CVPixelBufferRef CopyArtemisMetalFrame(uint64_t texture, aether_frame_output_plan plan) CF_RETURNS_RETAINED;
#endif
#endif

} // namespace aether::native_host
