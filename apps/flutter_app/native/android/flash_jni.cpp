#include "aether/native_host/flash_session.h"
#include "surface_frame.h"

#include <string>

namespace {

aether_flash_session *Session(jlong handle) {
    return reinterpret_cast<aether_flash_session *>(handle);
}

std::string Utf8(JNIEnv *env, jbyteArray bytes) {
    if (!bytes) return {};
    const auto size = env->GetArrayLength(bytes);
    std::string result(size, '\0');
    env->GetByteArrayRegion(bytes, 0, size, reinterpret_cast<jbyte *>(result.data()));
    return result;
}

bool OpenFlash(JNIEnv *env, jlong handle, jbyteArray path, jbyteArray storage, jbyteArray legacy,
               jbyteArray font) {
    try {
        const auto legacy_bank = Utf8(env, legacy);
        return aether_flash_session_open(Session(handle), Utf8(env, path).c_str(), Utf8(env, storage).c_str(),
                                        legacy_bank.empty() ? nullptr : legacy_bank.c_str(),
                                        Utf8(env, font).c_str());
    } catch (const std::exception &) {
        return false;
    }
}

} // namespace

#define FLASH_JNI(name) Java_org_github_krkr2_aether_flutter_preview_NativeFlash_##name

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(rendererAvailable)(JNIEnv *, jobject) {
    return aether_flash_session_renderer_available();
}

extern "C" JNIEXPORT jlong JNICALL FLASH_JNI(create)(JNIEnv *, jobject) {
    return reinterpret_cast<jlong>(aether_flash_session_create());
}

extern "C" JNIEXPORT void JNICALL FLASH_JNI(destroy)(JNIEnv *, jobject, jlong handle) {
    aether_flash_session_destroy(Session(handle));
}

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(open)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray storage, jbyteArray font) {
    return OpenFlash(env, handle, path, storage, nullptr, font);
}

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(openWithLegacy)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray storage, jbyteArray legacy, jbyteArray font) {
    return OpenFlash(env, handle, path, storage, legacy, font);
}

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(tick)(JNIEnv *, jobject, jlong handle, jdouble elapsed) {
    return aether_flash_session_tick(Session(handle), elapsed);
}

extern "C" JNIEXPORT void JNICALL FLASH_JNI(setPaused)(JNIEnv *, jobject, jlong handle, jboolean paused) {
    aether_flash_session_set_paused(Session(handle), paused);
}

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(input)(JNIEnv *, jobject, jlong handle, jint kind,
                                                        jdouble x, jdouble y, jint code, jint unicode) {
    return aether_flash_session_input(Session(handle), static_cast<aether_flash_input_kind>(kind), x, y, code, unicode);
}

extern "C" JNIEXPORT jlong JNICALL FLASH_JNI(size)(JNIEnv *, jobject, jlong handle) {
    aether_flash_frame frame{};
    if (!aether_flash_session_frame(Session(handle), &frame)) return 0;
    return (static_cast<jlong>(frame.width) << 32) | frame.height;
}

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(draw)(JNIEnv *env, jobject, jlong handle, jobject surface) {
    aether_flash_frame frame{};
    const auto pixels = aether_flash_session_frame(Session(handle), &frame);
    return pixels && DrawSurfaceFrame(env, surface, frame.width, frame.height, frame.stride_bytes, pixels);
}

extern "C" JNIEXPORT jbyteArray JNICALL FLASH_JNI(error)(JNIEnv *env, jobject, jlong handle) {
    const auto message = aether_flash_session_error(Session(handle));
    if (!message) return nullptr;
    const auto length = static_cast<jsize>(std::strlen(message));
    auto result = env->NewByteArray(length);
    if (result) env->SetByteArrayRegion(result, 0, length, reinterpret_cast<const jbyte *>(message));
    return result;
}

extern "C" JNIEXPORT jboolean JNICALL FLASH_JNI(audio)(JNIEnv *env, jobject, jlong handle, jfloatArray samples) {
    const auto length = env->GetArrayLength(samples);
    if (length < 2 || length % 2 != 0) return false;
    auto data = env->GetFloatArrayElements(samples, nullptr);
    if (!data) return false;
    const bool read = aether_flash_session_audio(Session(handle), data, length / 2);
    env->ReleaseFloatArrayElements(samples, data, read ? 0 : JNI_ABORT);
    return read;
}
