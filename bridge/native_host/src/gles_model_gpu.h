#pragma once

#include "engine_gpu_bridge.h"
#include "engine_runtime_provider.h"

#include <EGL/egl.h>
#include <memory>
#include <mutex>

namespace aether::native_host {

class GlesModelGpu {
public:
    enum class Profile { Cubism, Advhd };

    // Create, use and destroy the adapter on one runtime owner thread.
    static std::unique_ptr<GlesModelGpu> Create(Profile profile = Profile::Cubism);
    ~GlesModelGpu();

    class Scope {
    public:
        enum class Access { Owner, Startup };

        // During async OpenGame the engine excludes other provider calls and
        // joins the startup worker before the owner can destroy this context.
        explicit Scope(GlesModelGpu *gpu, Access access = Access::Owner);
        ~Scope();
        Scope(const Scope &) = delete;
        Scope &operator=(const Scope &) = delete;
        explicit operator bool() const { return gpu_ != nullptr; }

    private:
        void Leave();

        GlesModelGpu *gpu_ = nullptr;
        GlesModelGpu *previous_gpu_ = nullptr;
        EGLDisplay previous_display_ = EGL_NO_DISPLAY;
        EGLContext previous_context_ = EGL_NO_CONTEXT;
        EGLSurface previous_draw_ = EGL_NO_SURFACE;
        EGLSurface previous_read_ = EGL_NO_SURFACE;
        EGLenum previous_api_ = EGL_OPENGL_ES_API;
        std::unique_lock<std::recursive_mutex> context_lock_;
        std::unique_ptr<GlesModelGpu> startup_gpu_;
    };

    // The callbacks are visible only inside an active scope on this thread.
    static const TVPGodotGpuBridgeCallbacks *Callbacks();
    static const TVPGodotGpuBatchCallbacks *BatchCallbacks();
    static const TVPGodotGpuFilterCallbacks *FragmentCallbacks();

    // Passed only to the Android Artemis provider. Execution requires its GPU scope.
    static engine_runtime_fragment_shader_host_v1_t ArtemisFragmentHost();

private:
    explicit GlesModelGpu(Profile profile);
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

} // namespace aether::native_host
