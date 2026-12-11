#include "android_majiro.h"
#include "android_api26_provider.h"

#include <atomic>
#include <mutex>

namespace aether::native_host {
namespace {

std::atomic<const engine_runtime_provider_v1_t *> provider{nullptr};

} // namespace

void InitializeAndroidMajiro(JNIEnv *env, jobject application_context) {
    static std::once_flag started;
    std::call_once(started, [env, application_context] {
        using Descriptor = const engine_runtime_provider_v1_t *;
#ifdef AETHER_MAJIRO_ANDROID_OPENSL
        const auto load = LoadAndroidProvider<Descriptor>;
#else
        const auto load = LoadAndroidApi26Provider<Descriptor>;
#endif
        const auto *descriptor = load(
            env, application_context, "Majiro", "libaether_majiro_runtime.so", "AetherMajiroAndroidInitialize");
        provider.store(descriptor, std::memory_order_release);
    });
}

const engine_runtime_provider_v1_t *AndroidMajiroProvider() {
    return provider.load(std::memory_order_acquire);
}

} // namespace aether::native_host
