#include "cmvs_runtime_provider.h"

#include <jni.h>

using RegisterProvider = void (*)();

extern "C" __attribute__((visibility("default"))) RegisterProvider
AetherCmvsAndroidInitialize(JNIEnv *env, jobject application_context) {
    JavaVM *vm = nullptr;
    if (!application_context || env->GetJavaVM(&vm) != JNI_OK) return nullptr;
    const auto context = env->NewGlobalRef(application_context);
    if (!context) return nullptr;
    if (!aetherkiri::cmvs::InitializeAndroidContext(vm, context)) {
        env->DeleteGlobalRef(context);
        return nullptr;
    }
    // Audio threads can use this process-lifetime Application after the
    // Flutter activity has been detached and recreated.
    return aetherkiri::cmvs::RegisterRuntimeProvider;
}
