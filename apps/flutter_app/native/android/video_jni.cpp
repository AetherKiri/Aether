#include "aether/native_host/video_catalog.h"

#include <jni.h>
#include <cstring>
#include <limits>
#include <memory>
#include <optional>
#include <string>

#if defined(AETHER_FLUTTER_ANDROID_VIDEO)
#include "aether/native_host/video_session.h"
#include "surface_frame.h"
#endif

namespace {

std::optional<std::string> PathBytes(JNIEnv *env, jbyteArray bytes) {
    if (!bytes) return std::nullopt;
    const auto length = env->GetArrayLength(bytes);
    std::string path(length, '\0');
    env->GetByteArrayRegion(bytes, 0, length, reinterpret_cast<jbyte *>(path.data()));
    if (env->ExceptionCheck() || path.find('\0') != std::string::npos) return std::nullopt;
    return path;
}

jbyteArray Utf8Bytes(JNIEnv *env, const char *text) {
    if (!text) return nullptr;
    const auto length = std::strlen(text);
    if (length > static_cast<size_t>(std::numeric_limits<jsize>::max())) return nullptr;
    const auto size = static_cast<jsize>(length);
    const auto bytes = env->NewByteArray(size);
    if (bytes) env->SetByteArrayRegion(bytes, 0, size, reinterpret_cast<const jbyte *>(text));
    return bytes;
}

#if defined(AETHER_FLUTTER_ANDROID_VIDEO)
aether_video_session *Session(jlong handle) {
    return reinterpret_cast<aether_video_session *>(handle);
}

template<size_t N>
jlongArray Longs(JNIEnv *env, const jlong (&values)[N]) {
    const auto result = env->NewLongArray(N);
    if (result) env->SetLongArrayRegion(result, 0, N, values);
    return result;
}
#endif

} // namespace

#define VIDEO_JNI(name) Java_org_github_krkr2_aether_flutter_preview_NativeVideo_##name

extern "C" JNIEXPORT jbyteArray JNICALL VIDEO_JNI(catalog)(
    JNIEnv *env, jobject, jbyteArray root, jbyteArray relative, jint query) {
    if (query < AETHER_VIDEO_INSPECT || query > AETHER_VIDEO_SEARCH) return nullptr;
    try {
        const auto location = PathBytes(env, root);
        if (!location) return nullptr;
        const auto entry = PathBytes(env, relative);
        if (!entry) return nullptr;
        const std::unique_ptr<char, decltype(&aether_video_catalog_free)> catalog(
            aether_video_catalog(location->c_str(), entry->c_str(), static_cast<aether_video_query>(query)),
            aether_video_catalog_free);
        return Utf8Bytes(env, catalog.get());
    } catch (const std::exception &) {
        return nullptr;
    }
}

extern "C" JNIEXPORT jboolean JNICALL VIDEO_JNI(available)(JNIEnv *, jobject) {
#if defined(AETHER_FLUTTER_ANDROID_VIDEO)
    return JNI_TRUE;
#else
    return JNI_FALSE;
#endif
}

#if defined(AETHER_FLUTTER_ANDROID_VIDEO)
extern "C" JNIEXPORT jlong JNICALL VIDEO_JNI(create)(JNIEnv *, jobject) {
    try {
        return reinterpret_cast<jlong>(aether_video_session_create());
    } catch (const std::exception &) {
        return 0;
    }
}

extern "C" JNIEXPORT void JNICALL VIDEO_JNI(destroy)(JNIEnv *, jobject, jlong handle) {
    aether_video_session_destroy(Session(handle));
}

extern "C" JNIEXPORT jboolean JNICALL VIDEO_JNI(open)(JNIEnv *env, jobject, jlong handle, jbyteArray path) {
    try {
        const auto file = PathBytes(env, path);
        return file && aether_video_session_open(Session(handle), file->c_str());
    } catch (const std::exception &) {
        return false;
    }
}

extern "C" JNIEXPORT void JNICALL VIDEO_JNI(tick)(JNIEnv *, jobject, jlong handle, jint elapsed_ms) {
    if (elapsed_ms >= 0) aether_video_session_tick(Session(handle), static_cast<uint32_t>(elapsed_ms));
}

extern "C" JNIEXPORT void JNICALL VIDEO_JNI(setPaused)(JNIEnv *, jobject, jlong handle, jboolean paused) {
    aether_video_session_set_paused(Session(handle), paused);
}

extern "C" JNIEXPORT jboolean JNICALL VIDEO_JNI(seek)(JNIEnv *, jobject, jlong handle, jlong position_ms) {
    return aether_video_session_seek(Session(handle), position_ms);
}

extern "C" JNIEXPORT jboolean JNICALL VIDEO_JNI(setRate)(JNIEnv *, jobject, jlong handle, jdouble rate) {
    return aether_video_session_set_rate(Session(handle), rate);
}

extern "C" JNIEXPORT jdouble JNICALL VIDEO_JNI(rate)(JNIEnv *, jobject, jlong handle) {
    return aether_video_session_rate(Session(handle));
}

extern "C" JNIEXPORT jlongArray JNICALL VIDEO_JNI(state)(JNIEnv *env, jobject, jlong handle) {
    const auto state = aether_video_session_state(Session(handle));
    const jlong values[] = {state.status, state.position_ms, state.duration_ms, state.seekable};
    return Longs(env, values);
}

extern "C" JNIEXPORT jlongArray JNICALL VIDEO_JNI(frameInfo)(JNIEnv *env, jobject, jlong handle) {
    aether_video_frame frame{};
    if (!aether_video_session_frame(Session(handle), &frame)) return nullptr;
    const jlong values[] = {frame.width, frame.height, static_cast<jlong>(frame.serial)};
    return Longs(env, values);
}

extern "C" JNIEXPORT jboolean JNICALL VIDEO_JNI(draw)(JNIEnv *env, jobject, jlong handle, jobject surface) {
    aether_video_frame frame{};
    const auto pixels = aether_video_session_frame(Session(handle), &frame);
    return surface && pixels && DrawSurfaceFrame(env, surface, frame.width, frame.height, frame.stride_bytes, pixels);
}

extern "C" JNIEXPORT jbyteArray JNICALL VIDEO_JNI(error)(JNIEnv *env, jobject, jlong handle) {
    return Utf8Bytes(env, aether_video_session_error(Session(handle)));
}

extern "C" JNIEXPORT jbyteArray JNICALL VIDEO_JNI(subtitleTracks)(JNIEnv *env, jobject, jlong handle) {
    return Utf8Bytes(env, aether_video_session_subtitle_tracks(Session(handle)));
}

extern "C" JNIEXPORT jint JNICALL VIDEO_JNI(selectedSubtitle)(JNIEnv *, jobject, jlong handle) {
    return aether_video_session_selected_subtitle(Session(handle));
}

extern "C" JNIEXPORT jboolean JNICALL VIDEO_JNI(selectSubtitle)(JNIEnv *, jobject, jlong handle, jint track) {
    return aether_video_session_select_subtitle(Session(handle), track);
}

extern "C" JNIEXPORT jbyteArray JNICALL VIDEO_JNI(subtitleText)(JNIEnv *env, jobject, jlong handle) {
    return Utf8Bytes(env, aether_video_session_subtitle_text(Session(handle)));
}
#endif
