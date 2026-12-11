#include "majiro_provider.h"

#include <jni.h>

extern "C" void aether_majiro_set_android_context(void *vm, void *context);

extern "C" AETHER_MAJIRO_API const engine_runtime_provider_v1_t *
AetherMajiroAndroidInitialize(JNIEnv *env, jobject application_context) {
    JavaVM *vm = nullptr;
    if (!application_context || env->GetJavaVM(&vm) != JNI_OK) return nullptr;
    const auto context = env->NewGlobalRef(application_context);
    if (!context) return nullptr;
    // CPAL can use JNI from its own threads long after the activity is recreated.
    // The application, global reference and provider image live for the process.
    aether_majiro_set_android_context(vm, context);
    return AetherMajiroProvider();
}
