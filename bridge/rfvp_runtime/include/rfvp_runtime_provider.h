#pragma once

struct TVPGodotGpuBridgeCallbacks;
struct TVPGodotGpuBatchCallbacks;

namespace aetherkiri::rfvp {
#if defined(__ANDROID__)
bool InitializeAndroidContext(void* vm, void* application);
#endif
void RegisterRuntimeProvider();
void RegisterGpuBridge(const TVPGodotGpuBridgeCallbacks* callbacks,
                       const TVPGodotGpuBatchCallbacks* batch_callbacks);
}
