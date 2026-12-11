#pragma once

#include <jni.h>

namespace aether::native_host {

void InitializeAndroidSiglus(JNIEnv *env, jobject application_context);

} // namespace aether::native_host
