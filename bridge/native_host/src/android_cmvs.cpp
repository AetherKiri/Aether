#include "android_cmvs.h"
#include "android_api26_provider.h"

#include <atomic>
#include <mutex>

namespace aether::native_host {
namespace {

std::atomic<CmvsRegistration> register_provider{nullptr};

} // namespace

void InitializeAndroidCmvs(JNIEnv *env, jobject application_context) {
    static std::once_flag started;
    std::call_once(started, [env, application_context] {
        const auto provider = LoadAndroidApi26Provider<CmvsRegistration>(env, application_context, "CMVS",
            "libaether_cmvs_android_runtime.so", "AetherCmvsAndroidInitialize");
        register_provider.store(provider, std::memory_order_release);
    });
}

CmvsRegistration AndroidCmvsRegistration() {
    return register_provider.load(std::memory_order_acquire);
}

} // namespace aether::native_host
