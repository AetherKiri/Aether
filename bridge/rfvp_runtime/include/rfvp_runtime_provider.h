#pragma once

#if defined(__ANDROID__)
// application_context must be a JNI global reference valid for the process lifetime.
extern "C" __attribute__((visibility("default"))) bool aether_rfvp_android_initialize(
    void* java_vm, void* application_context);
#endif

struct TVPGodotGpuBridgeCallbacks;
struct TVPGodotGpuBatchCallbacks;

namespace aetherkiri::rfvp {
#if defined(__ANDROID__)
__attribute__((visibility("default")))
#endif
void RegisterRuntimeProvider();
void RegisterGpuBridge(const TVPGodotGpuBridgeCallbacks* callbacks,
                       const TVPGodotGpuBatchCallbacks* batch_callbacks);
}
