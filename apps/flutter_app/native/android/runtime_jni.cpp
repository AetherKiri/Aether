#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_playback.h"
#include "aether/native_host/runtime_session.h"

#include <android/native_window_jni.h>
#include <jni.h>
#include <nlohmann/json.hpp>

#include <cstring>
#include <limits>
#include <memory>
#include <new>
#include <optional>
#include <string>
#include <vector>

// Reuse the existing Android application context holder in engine_api.
extern "C" void Java_org_github_krkr2_aetherkiri_EngineBridge_nativeSetApplicationContext(
    JNIEnv *, jobject, jobject);

namespace {
namespace routing = aether::native_host;
using Json = nlohmann::json;

struct Playback {
    std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)>
        player{aether_runtime_playback_create(), aether_runtime_playback_destroy};
    std::optional<uint64_t> serial;
    engine_frame_desc_t frame{};
    std::vector<uint8_t> pixels;
    bool pending_frame = false;
};

Playback &FromHandle(jlong handle) {
    return *reinterpret_cast<Playback *>(handle);
}

std::string ReadUtf8(JNIEnv *env, jbyteArray bytes) {
    if (!bytes) return {};
    const auto length = env->GetArrayLength(bytes);
    std::string text(length, '\0');
    env->GetByteArrayRegion(bytes, 0, length, reinterpret_cast<jbyte *>(text.data()));
    return text;
}

// Escape Unicode so the JSON can pass through JNI's modified UTF-8 API.
jstring WriteJson(JNIEnv *env, const Json &data) {
    return env->NewStringUTF(data.dump(-1, ' ', true, Json::error_handler_t::replace).c_str());
}

Json Error(const aether_runtime_playback *player) {
    const char *message = aether_runtime_playback_error(player);
    return message ? Json(message) : Json(nullptr);
}
} // namespace

#define RUNTIME_JNI(name) Java_org_github_krkr2_aether_flutter_preview_NativeRuntime_##name

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(initialize)(JNIEnv *env, jobject self, jobject context) {
    Java_org_github_krkr2_aetherkiri_EngineBridge_nativeSetApplicationContext(env, self, context);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(providers)(JNIEnv *env, jobject) {
    Json providers = Json::array();
    for (size_t index = 0; index < aether_runtime_playback_provider_count(); ++index) {
        providers.push_back(aether_runtime_playback_provider_at(index));
    }
    return WriteJson(env, providers);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(inspect)(JNIEnv *env, jobject, jbyteArray path) {
    try {
        const auto &sessions = routing::RegisterProviders();
        const routing::LaunchCapabilities capabilities{
            routing::RegisteredLaunchProviders(), sessions, {}, true, false};
        const routing::LaunchEnvironment environment{
            aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto info = routing::InspectGameImport(environment, ReadUtf8(env, path));
        if (!info) return nullptr;
        Json result{
            {"title", info->title.empty() ? "Game" : info->title},
            {"runtime", info->metadata.engine},
            {"metadataSignals", info->metadata.signals},
            {"canPlay", info->route.host == routing::LaunchHost::Native},
            {"routeReason", routing::LaunchReasonName(info->route.reason)},
        };
        if (!info->launch_file.empty()) result["launchFile"] = info->launch_file;
        return WriteJson(env, result);
    } catch (const std::exception &) {
        return nullptr;
    }
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(create)(JNIEnv *, jobject) {
    auto playback = std::unique_ptr<Playback>(new (std::nothrow) Playback);
    return playback && playback->player ? reinterpret_cast<jlong>(playback.release()) : 0;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(destroy)(JNIEnv *, jobject, jlong handle) {
    delete &FromHandle(handle);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(open)(
    JNIEnv *env, jobject, jlong handle, jbyteArray path, jbyteArray selected, jbyteArray app_storage,
    jbyteArray font, jbyteArray library) {
    auto *player = FromHandle(handle).player.get();
    const bool started = aether_runtime_playback_open_with_library(
        player, ReadUtf8(env, path).c_str(), ReadUtf8(env, selected).c_str(),
        ReadUtf8(env, app_storage).c_str(), ReadUtf8(env, font).c_str(), ReadUtf8(env, library).c_str());
    Json reply{{"started", started}};
    aether_runtime_launch_info route{};
    if (aether_runtime_playback_launch_info(player, &route)) {
        reply["route"] = {{"runtime", route.runtime}, {"host", route.host}, {"reason", route.reason}};
    }
    if (!started) reply["message"] = Error(player);
    return WriteJson(env, reply);
}

extern "C" JNIEXPORT jint JNICALL RUNTIME_JNI(tick)(JNIEnv *, jobject, jlong handle) {
    return aether_runtime_playback_tick(FromHandle(handle).player.get());
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(error)(JNIEnv *env, jobject, jlong handle) {
    return WriteJson(env, {{"message", Error(FromHandle(handle).player.get())}});
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(setPaused)(
    JNIEnv *, jobject, jlong handle, jboolean paused) {
    return aether_runtime_playback_set_paused(FromHandle(handle).player.get(), paused);
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(input)(
    JNIEnv *, jobject, jlong handle, jint type, jint key, jint unicode, jdouble x,
    jdouble y, jdouble scroll, jint button, jint pointer, jboolean cancelled) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = type;
    event.key_code = key;
    event.unicode_codepoint = unicode;
    event.x = x;
    event.y = y;
    event.delta_y = scroll;
    event.button = button;
    event.pointer_id = pointer;
    if (cancelled) event.modifiers = ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    aether_runtime_playback_input(FromHandle(handle).player.get(), &event);
}

extern "C" JNIEXPORT jstring JNICALL RUNTIME_JNI(pollRequest)(JNIEnv *env, jobject, jlong handle) {
    aether_runtime_platform_request request{};
    if (!aether_runtime_playback_poll_platform_request(FromHandle(handle).player.get(), &request)) return nullptr;
    return WriteJson(env, {{"operation", request.operation}, {"argument", request.argument}});
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(submitResponse)(
    JNIEnv *env, jobject, jlong handle, jbyteArray operation, jbyteArray argument) {
    return aether_runtime_playback_submit_platform_response(FromHandle(handle).player.get(),
        ReadUtf8(env, operation).c_str(), ReadUtf8(env, argument).c_str());
}

extern "C" JNIEXPORT jlong JNICALL RUNTIME_JNI(readFrame)(JNIEnv *, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    engine_frame_desc_t next{};
    const auto *pixels = aether_runtime_playback_read_frame(playback.player.get(),
        playback.serial ? &*playback.serial : nullptr, &next);
    if (pixels) {
        if (next.width > std::numeric_limits<int32_t>::max() ||
            next.height > std::numeric_limits<int32_t>::max()) return -1;
        try {
            playback.pixels.assign(pixels, pixels + static_cast<size_t>(next.stride_bytes) * next.height);
        } catch (const std::bad_alloc &) {
            return -1;
        }
        playback.serial = next.frame_serial;
        playback.frame = next;
        playback.pending_frame = true;
    }
    if (!playback.pending_frame) return 0;
    return (static_cast<jlong>(playback.frame.width) << 32u) | playback.frame.height;
}

extern "C" JNIEXPORT void JNICALL RUNTIME_JNI(invalidateFrame)(JNIEnv *, jobject, jlong handle) {
    auto &playback = FromHandle(handle);
    playback.pending_frame = playback.serial.has_value();
}

extern "C" JNIEXPORT jboolean JNICALL RUNTIME_JNI(drawFrame)(
    JNIEnv *env, jobject, jlong handle, jobject surface) {
    auto &playback = FromHandle(handle);
    if (!playback.pending_frame) return false;
    const auto &frame = playback.frame;
    const auto width = static_cast<int32_t>(frame.width);
    const auto height = static_cast<int32_t>(frame.height);
    const std::unique_ptr<ANativeWindow, decltype(&ANativeWindow_release)> window(
        ANativeWindow_fromSurface(env, surface), ANativeWindow_release);
    if (!window) return false;
    if (ANativeWindow_getWidth(window.get()) != width || ANativeWindow_getHeight(window.get()) != height ||
        ANativeWindow_getFormat(window.get()) != WINDOW_FORMAT_RGBA_8888) {
        if (ANativeWindow_setBuffersGeometry(window.get(), width, height, WINDOW_FORMAT_RGBA_8888) != 0) return false;
    }

    ANativeWindow_Buffer buffer{};
    if (ANativeWindow_lock(window.get(), &buffer, nullptr) != 0) return false;
    const bool compatible = buffer.bits && buffer.width == width && buffer.height == height &&
        buffer.stride >= width && buffer.format == WINDOW_FORMAT_RGBA_8888;
    if (compatible) {
        auto *target = static_cast<uint8_t *>(buffer.bits);
        const size_t stride = static_cast<size_t>(buffer.stride) * 4;
        for (int32_t row = 0; row < height; ++row) {
            std::memcpy(target + row * stride, playback.pixels.data() + row * static_cast<size_t>(frame.stride_bytes),
                        static_cast<size_t>(width) * 4);
        }
    }
    const bool posted = ANativeWindow_unlockAndPost(window.get()) == 0;
    if (compatible && posted) playback.pending_frame = false;
    return compatible && posted;
}
