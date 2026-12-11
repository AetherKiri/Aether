#pragma once

#include "aether/native_host/frame_output.h"
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
#include "frame_effects.h"
#endif

#include <android/native_window_jni.h>
#include <EGL/egl.h>
#include <GLES3/gl3.h>

// Owned by one serialized playback session. Provider EGL state belongs to the
// caller.
class AndroidFrameGpu {
public:
    AndroidFrameGpu() = default;
    AndroidFrameGpu(const AndroidFrameGpu &) = delete;
    AndroidFrameGpu &operator=(const AndroidFrameGpu &) = delete;
    ~AndroidFrameGpu();

    enum class Result { posted, wait_for_surface, use_cpu };
    Result Draw(JNIEnv *env, jobject surface,
                const aether_frame_output_source &source,
                aether_frame_output_plan plan, bool *enhanced_frame = nullptr);
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    void ConfigureEnhancement(std::string kind, std::string mode, std::vector<std::string> chain);
#endif
    void Disconnect();
    void ReleaseSurface();

private:
    struct Program {
        GLuint id = 0;
        GLint output_size = -1;
        GLint vertical = -1;
    };
    struct AxisTexture {
        GLuint id = 0;
        uint32_t source = 0, target = 0, sampling = 0;
    };
    bool PrepareAxis(AxisTexture &axis, uint32_t source, uint32_t target,
                     uint32_t sampling);
    bool Connect(ANativeWindow *window, aether_frame_output_size size, bool advanced, bool compute);
    bool Render(const aether_frame_output_source &source,
                aether_frame_output_plan plan, bool &enhanced_frame);
    void Reset();
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    AndroidFrameEffects effects_;
    Program present_;
#endif

    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLConfig config_ = nullptr;
    EGLContext context_ = EGL_NO_CONTEXT;
    EGLSurface surface_ = EGL_NO_SURFACE;
    ANativeWindow *window_ = nullptr;
    unsigned resize_waits_ = 0;
    bool capabilities_checked_ = false;
    bool half_float_target_ = false;
    ANativeWindow *failed_window_ = nullptr;
    aether_frame_output_size surface_size_{};
    aether_frame_output_size failed_size_{};
    Program linear_, bicubic_, lanczos_;
    GLuint source_texture_ = 0;
    GLuint intermediate_texture_ = 0;
    GLuint horizontal_texture_ = 0;
    aether_frame_output_size horizontal_size_{};
    AxisTexture x_weights_, y_weights_;
    GLuint framebuffer_ = 0;
    aether_frame_output_size uploaded_size_{};
    aether_frame_output_size intermediate_size_{};
};
