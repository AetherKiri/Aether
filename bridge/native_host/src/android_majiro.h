#pragma once

#include "engine_runtime_provider.h"

#include <jni.h>

namespace aether::native_host {

void InitializeAndroidMajiro(JNIEnv *env, jobject application_context);
const engine_runtime_provider_v1_t *AndroidMajiroProvider();

} // namespace aether::native_host
