#ifndef AETHER_FLUTTER_LINUX_ENTIS_GL_CONTEXT_H_
#define AETHER_FLUTTER_LINUX_ENTIS_GL_CONTEXT_H_

#include <EGL/egl.h>
#include <GL/glx.h>

#undef None

// SDL caches its current context per thread. GTK can change the real binding
// between provider calls without updating that cache.
class EntisGlContext {
 private:
  struct Binding {
    Display* glx_display = nullptr;
    GLXContext glx_context = nullptr;
    GLXDrawable glx_draw = 0;
    GLXDrawable glx_read = 0;
    EGLDisplay egl_display = EGL_NO_DISPLAY;
    EGLContext egl_context = EGL_NO_CONTEXT;
    EGLSurface egl_draw = EGL_NO_SURFACE;
    EGLSurface egl_read = EGL_NO_SURFACE;
    EGLenum egl_api = EGL_NONE;

    static Binding Capture() {
      Binding binding;
      binding.glx_context = glXGetCurrentContext();
      if (binding.glx_context) {
        binding.glx_display = glXGetCurrentDisplay();
        binding.glx_draw = glXGetCurrentDrawable();
        binding.glx_read = glXGetCurrentReadDrawable();
      }
      binding.egl_api = eglQueryAPI();
      binding.egl_context = eglGetCurrentContext();
      if (binding.egl_context != EGL_NO_CONTEXT) {
        binding.egl_display = eglGetCurrentDisplay();
        binding.egl_draw = eglGetCurrentSurface(EGL_DRAW);
        binding.egl_read = eglGetCurrentSurface(EGL_READ);
      }
      return binding;
    }

    void MakeCurrent() const {
      if (!glx_context && glXGetCurrentContext()) {
        glXMakeContextCurrent(glXGetCurrentDisplay(), 0, 0, nullptr);
      }
      if (egl_context == EGL_NO_CONTEXT && eglGetCurrentContext() != EGL_NO_CONTEXT) {
        eglMakeCurrent(eglGetCurrentDisplay(), EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
      }
      if (glx_context) glXMakeContextCurrent(glx_display, glx_draw, glx_read, glx_context);
      if (egl_api != EGL_NONE && eglQueryAPI() != egl_api) eglBindAPI(egl_api);
      if (egl_context != EGL_NO_CONTEXT) {
        eglMakeCurrent(egl_display, egl_draw, egl_read, egl_context);
      }
    }
  };

 public:
  class Scope {
   public:
    explicit Scope(Binding& engine) : engine_(engine), gtk_(Binding::Capture()) {
      engine_.MakeCurrent();
    }
    Scope(const Scope&) = delete;
    Scope& operator=(const Scope&) = delete;
    ~Scope() {
      engine_ = Binding::Capture();
      gtk_.MakeCurrent();
    }

   private:
    Binding& engine_;
    const Binding gtk_;
  };

  Scope Activate() { return Scope(engine_); }
  void Reset() { engine_ = {}; }

 private:
  Binding engine_;
};

#endif  // AETHER_FLUTTER_LINUX_ENTIS_GL_CONTEXT_H_
