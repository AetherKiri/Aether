#pragma once

#include <android/native_window_jni.h>

#include <cstdint>
#include <cstring>
#include <memory>

inline bool DrawSurfaceFrame(JNIEnv *env, jobject surface, int32_t width, int32_t height,
                             size_t source_stride, const uint8_t *source) {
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
            std::memcpy(target + row * stride, source + row * source_stride, static_cast<size_t>(width) * 4);
        }
    }
    const bool posted = ANativeWindow_unlockAndPost(window.get()) == 0;
    return compatible && posted;
}
