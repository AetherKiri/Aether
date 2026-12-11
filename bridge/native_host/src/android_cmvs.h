#pragma once

#include <jni.h>

namespace aether::native_host {

using CmvsRegistration = void (*)();
void InitializeAndroidCmvs(JNIEnv *env, jobject application_context);
CmvsRegistration AndroidCmvsRegistration();

} // namespace aether::native_host
