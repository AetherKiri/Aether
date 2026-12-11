#pragma once

#include "aether/native_host/frame_output.h"

#include <android/native_window_jni.h>

#include <cstdint>
#include <memory>

template <typename Fill>
inline bool PostSurfaceFrame(JNIEnv *env, jobject surface, aether_frame_output_size output, Fill fill) {
    if (!output.width || !output.height || output.width > INT32_MAX || output.height > INT32_MAX) return false;
    const auto width = static_cast<int32_t>(output.width);
    const auto height = static_cast<int32_t>(output.height);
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
    bool copied = false;
    if (compatible) {
        const size_t stride = static_cast<size_t>(buffer.stride) * 4;
        const aether_frame_output_target target{
            static_cast<uint8_t *>(buffer.bits), stride * output.height, stride, output};
        copied = fill(target);
    }
    const bool posted = ANativeWindow_unlockAndPost(window.get()) == 0;
    return copied && posted;
}

inline bool DrawSurfaceFrame(JNIEnv *env, jobject surface, uint32_t width, uint32_t height,
                             size_t stride, const uint8_t *source) {
    const aether_frame_output_size size{width, height};
    const aether_frame_output_source frame{source, stride * height, stride, size};
    return PostSurfaceFrame(env, surface, size, [&](const aether_frame_output_target &target) {
        return aether_frame_output_blit(&frame, &target, 0);
    });
}
