#include "android_siglus.h"

#include <mutex>

extern "C" void siglus_android_init_context(void *java_vm, void *context);

namespace aether::native_host {

void InitializeAndroidSiglus(JNIEnv *env, jobject application_context) {
    static std::mutex mutex;
    static jobject context = nullptr;
    std::lock_guard lock(mutex);
    if (context || !application_context) return;

    JavaVM *vm = nullptr;
    if (env->GetJavaVM(&vm) != JNI_OK) return;
    // Rust keeps this reference for the process. The generic JNI holder can
    // replace its reference when Flutter recreates its Activity.
    context = env->NewGlobalRef(application_context);
    if (context) siglus_android_init_context(vm, context);
}

} // namespace aether::native_host
