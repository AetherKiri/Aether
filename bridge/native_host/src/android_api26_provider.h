#pragma once

#include <android/api-level.h>
#include <android/log.h>
#include <dlfcn.h>
#include <jni.h>

namespace aether::native_host {

template<typename Result>
Result LoadAndroidProvider(JNIEnv *env, jobject context,
                           const char *name, const char *image, const char *symbol) {
    void *library = dlopen(image, RTLD_NOW | RTLD_LOCAL);
    if (!library) {
        __android_log_print(ANDROID_LOG_WARN, "AetherRuntime", "%s is unavailable: %s", name, dlerror());
        return {};
    }
    using Initialize = Result (*)(JNIEnv *, jobject);
    const auto initialize = reinterpret_cast<Initialize>(dlsym(library, symbol));
    const Result result = initialize ? initialize(env, context) : Result{};
    if (result) return result; // The engine registry retains provider callbacks.
    __android_log_print(ANDROID_LOG_WARN, "AetherRuntime", "%s initialization failed", name);
    dlclose(library);
    return {};
}

// AAudio is unavailable on API 24/25. The caller runs initialization once.
template<typename Result>
Result LoadAndroidApi26Provider(JNIEnv *env, jobject context,
                                const char *name, const char *image, const char *symbol) {
    if (android_get_device_api_level() < 26) return {};
    return LoadAndroidProvider<Result>(env, context, name, image, symbol);
}

} // namespace aether::native_host
