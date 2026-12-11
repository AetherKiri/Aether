#include "frame_gpu.h"

#include <EGL/eglext.h>
#include <android/log.h>
#include <array>
#include <cmath>
#include <cstring>
#include <vector>
#include <utility>
#include <memory>

namespace {
    constexpr const char *vertex = R"(#version 300 es
void main() {
    vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
})";

    constexpr const char *fragment = R"(
precision highp float;
precision highp int;
uniform highp sampler2D image;
uniform vec2 outputSize;
uniform highp sampler2D weights;
uniform bool vertical;
out vec4 color;
void main() {
#ifdef PRESENT
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    pixel.y = int(outputSize.y - gl_FragCoord.y);
    color = texelFetch(image, pixel, 0);
#elif defined(LINEAR)
    ivec2 extent = textureSize(image, 0);
    vec2 p = gl_FragCoord.xy * vec2(extent) / outputSize - 0.5;
    ivec2 base = ivec2(floor(p));
    uvec2 w = uvec2(floor(fract(p) * 256.0 + 0.5));
    ivec2 lo = clamp(base, ivec2(0), extent-1);
    ivec2 hi = clamp(base+1, ivec2(0), extent-1);
    uvec3 tl = uvec3(round(texelFetch(image, lo, 0).rgb * 255.0));
    uvec3 tr = uvec3(round(texelFetch(image, ivec2(hi.x,lo.y), 0).rgb * 255.0));
    uvec3 bl = uvec3(round(texelFetch(image, ivec2(lo.x,hi.y), 0).rgb * 255.0));
    uvec3 br = uvec3(round(texelFetch(image, hi, 0).rgb * 255.0));
    uvec3 top = tl * (256u-w.x) + tr * w.x;
    uvec3 bottom = bl * (256u-w.x) + br * w.x;
    color = vec4(vec3((top*(256u-w.y) + bottom*w.y + 32768u) / 65536u) / 255.0, 1.0);
#else
    ivec2 pixel = ivec2(gl_FragCoord.xy);
    if (vertical) pixel.y = int(outputSize.y - gl_FragCoord.y);
    int index = vertical ? pixel.y : pixel.x;
    vec4 first = texelFetch(weights, ivec2(0, index), 0);
    vec4 last = texelFetch(weights, ivec2(1, index), 0);
    int base = int(last.z);
    ivec2 extent = textureSize(image, 0) - 1;
#ifdef CUBIC
    const int taps = 4, offset = -1;
#else
    const int taps = 6, offset = -2;
#endif
    vec3 sum = vec3(0.0);
    for (int i = 0; i < taps; ++i) {
        int sampleIndex = base + offset + i;
        ivec2 at = vertical ? ivec2(pixel.x, sampleIndex) : ivec2(sampleIndex, pixel.y);
        float weight = i < 4 ? first[i] : last[i-4];
        sum += texelFetch(image, clamp(at, ivec2(0), extent), 0).rgb * weight;
    }
    // The horizontal half-float target keeps signed ringing for the final vertical pass.
    color = vec4(vertical ? clamp(sum, 0.0, 1.0) : sum, 1.0);
#endif
})";

    GLuint Compile(GLenum type, GLsizei count, const char *const *source) {
        const GLuint shader = glCreateShader(type);
        glShaderSource(shader, count, source, nullptr);
        glCompileShader(shader);
        GLint ok = GL_FALSE;
        glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
        if(ok)
            return shader;
        glDeleteShader(shader);
        return 0;
    }

    GLuint MakeProgram(const char *mode) {
        const char *pieces[] = { "#version 300 es\n", mode, fragment };
        const GLuint vs = Compile(GL_VERTEX_SHADER, 1, &vertex);
        const GLuint fs = Compile(GL_FRAGMENT_SHADER, 3, pieces);
        GLuint program = 0;
        if(vs && fs) {
            program = glCreateProgram();
            glAttachShader(program, vs);
            glAttachShader(program, fs);
            glLinkProgram(program);
            GLint ok = GL_FALSE;
            glGetProgramiv(program, GL_LINK_STATUS, &ok);
            if(!ok) {
                glDeleteProgram(program);
                program = 0;
            }
        }
        glDeleteShader(vs);
        glDeleteShader(fs);
        return program;
    }

    bool SameSize(aether_frame_output_size a, aether_frame_output_size b) {
        return a.width == b.width && a.height == b.height;
    }

    void BindTexture(GLuint &texture, aether_frame_output_size &allocated,
                     aether_frame_output_size size, GLenum format = GL_RGBA8) {
        if(texture && SameSize(allocated, size)) {
            glBindTexture(GL_TEXTURE_2D, texture);
            return;
        }
        if(texture) glDeleteTextures(1, &texture);
        glGenTextures(1, &texture);
        glBindTexture(GL_TEXTURE_2D, texture);
        glTexStorage2D(GL_TEXTURE_2D, 1, format, size.width, size.height);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        allocated = size;
    }

    struct PreviousEgl {
        EGLenum api = eglQueryAPI();
        EGLDisplay display = eglGetCurrentDisplay();
        EGLContext context = eglGetCurrentContext();
        EGLSurface draw = eglGetCurrentSurface(EGL_DRAW);
        EGLSurface read = eglGetCurrentSurface(EGL_READ);

        bool Restore(EGLDisplay presenter, EGLContext owned) const {
            if(owned != EGL_NO_CONTEXT && eglGetCurrentContext() == owned &&
               (context == EGL_NO_CONTEXT || api != EGL_OPENGL_ES_API)) {
                if(!eglMakeCurrent(presenter, EGL_NO_SURFACE, EGL_NO_SURFACE,
                                   EGL_NO_CONTEXT))
                    return false;
            }
            if(!eglBindAPI(api))
                return false;
            if(context == EGL_NO_CONTEXT)
                return true;
            return eglMakeCurrent(display, draw, read, context) == EGL_TRUE;
        }
    };
} // namespace

AndroidFrameGpu::~AndroidFrameGpu() { Reset(); }

#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
void AndroidFrameGpu::ConfigureEnhancement(std::string kind, std::string mode, std::vector<std::string> chain) {
    if(context_ != EGL_NO_CONTEXT) Reset();
    effects_.Configure(std::move(kind), std::move(mode), std::move(chain));
}
#endif

void AndroidFrameGpu::Disconnect() {
    if(surface_ != EGL_NO_SURFACE)
        eglDestroySurface(display_, surface_);
    surface_ = EGL_NO_SURFACE;
    if(window_)
        ANativeWindow_release(window_);
    window_ = nullptr;
    surface_size_ = {};
    resize_waits_ = 0;
}

void AndroidFrameGpu::ReleaseSurface() {
    Disconnect();
    if(failed_window_)
        ANativeWindow_release(failed_window_);
    failed_window_ = nullptr;
    failed_size_ = {};
}

void AndroidFrameGpu::Reset() {
    ReleaseSurface();
    if(context_ != EGL_NO_CONTEXT)
        eglDestroyContext(display_, context_);
    context_ = EGL_NO_CONTEXT;
    // The default display can also own the active game or Flutter context.
    display_ = EGL_NO_DISPLAY;
    config_ = nullptr;
    capabilities_checked_ = false;
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    effects_.ContextDestroyed();
    present_ = {};
#endif
    linear_ = {};
    bicubic_ = {};
    lanczos_ = {};
    source_texture_ = intermediate_texture_ = horizontal_texture_ =
        framebuffer_ = 0;
    uploaded_size_ = {};
    intermediate_size_ = {};
    horizontal_size_ = {};
    x_weights_ = {};
    y_weights_ = {};
}

bool AndroidFrameGpu::Connect(ANativeWindow *window,
                              aether_frame_output_size size, bool advanced, bool compute) {
    if(!eglBindAPI(EGL_OPENGL_ES_API))
        return false;
    if(context_ == EGL_NO_CONTEXT) {
        display_ = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if(display_ == EGL_NO_DISPLAY ||
           !eglInitialize(display_, nullptr, nullptr))
            return false;
        const EGLint config[] = { EGL_SURFACE_TYPE,
                                  EGL_WINDOW_BIT,
                                  EGL_RENDERABLE_TYPE,
                                  EGL_OPENGL_ES3_BIT_KHR,
                                  EGL_RED_SIZE,
                                  8,
                                  EGL_GREEN_SIZE,
                                  8,
                                  EGL_BLUE_SIZE,
                                  8,
                                  EGL_ALPHA_SIZE,
                                  8,
                                  EGL_NONE };
        EGLint count = 0;
        if(!eglChooseConfig(display_, config, &config_, 1, &count) || !count)
            return false;
        if(compute) {
            const EGLint attributes[] = { EGL_CONTEXT_MAJOR_VERSION_KHR, 3,
                                          EGL_CONTEXT_MINOR_VERSION_KHR, 1, EGL_NONE };
            context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, attributes);
        }
        if(context_ == EGL_NO_CONTEXT) {
            const EGLint attributes[] = { EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE };
            context_ = eglCreateContext(display_, config_, EGL_NO_CONTEXT, attributes);
        }
        if(context_ == EGL_NO_CONTEXT)
            return false;
    }
    if(window != window_ || !SameSize(surface_size_, size)) {
        Disconnect();
        surface_ = eglCreateWindowSurface(display_, config_, window, nullptr);
        if(surface_ == EGL_NO_SURFACE)
            return false;
        ANativeWindow_acquire(window);
        window_ = window;
        surface_size_ = size;
    }
    if(!eglMakeCurrent(display_, surface_, surface_, context_) ||
       eglGetCurrentContext() != context_)
        return false;
    if(!capabilities_checked_) {
        if(!glGetString(GL_VERSION))
            return false;
        GLint major = 0, minor = 0, extensions = 0;
        glGetIntegerv(GL_MAJOR_VERSION, &major);
        glGetIntegerv(GL_MINOR_VERSION, &minor);
        if(major < 3)
            return false;
        bool half_float_target = major > 3 || (major == 3 && minor >= 2);
        glGetIntegerv(GL_NUM_EXTENSIONS, &extensions);
        for(GLint index = 0; !half_float_target && index < extensions;
            ++index) {
            const auto *name = reinterpret_cast<const char *>(
                glGetStringi(GL_EXTENSIONS, index));
            half_float_target = name &&
                (std::strcmp(name, "GL_EXT_color_buffer_half_float") == 0 ||
                 std::strcmp(name, "GL_EXT_color_buffer_float") == 0);
        }
        if(glGetError() != GL_NO_ERROR)
            return false;
        half_float_target_ = half_float_target;
        capabilities_checked_ = true;
    }
    return !advanced || half_float_target_;
}

bool AndroidFrameGpu::PrepareAxis(AxisTexture &axis, uint32_t source,
                                  uint32_t target, uint32_t sampling) {
    if(axis.source == source && axis.target == target &&
       axis.sampling == sampling)
        return true;
    // Two RGBA32F texels per output coordinate carry the signed Catmull–Rom or
    // normalized Lanczos-3 weights and the unclamped source index.
    std::vector<std::array<float, 8>> rows;
    try {
        rows.resize(target);
    } catch(const std::bad_alloc &) {
        return false;
    }
    for(uint32_t i = 0; i < target; ++i) {
        const double position = (i + 0.5) * source / target - 0.5;
        const auto base = std::floor(position);
        const float f = static_cast<float>(position - base);
        auto &row = rows[i];
        if(sampling == AETHER_FRAME_OUTPUT_BICUBIC) {
            const float s = f * f, c = s * f;
            row = { -0.5f * c + s - 0.5f * f, 1.5f * c - 2.5f * s + 1.f,
                    -1.5f * c + 2.f * s + 0.5f * f, 0.5f * c - 0.5f * s };
        } else {
            const auto sinc = [](float v) {
                constexpr float pi = 3.141592653589793f;
                return std::abs(v) < 0.0001f ? 1.f
                                             : std::sin(pi * v) / (pi * v);
            };
            float total = 0.f;
            for(int tap = 0; tap < 6; ++tap) {
                const float d = static_cast<float>(tap - 2) - f;
                row[tap] = std::abs(d) < 3.f ? sinc(d) * sinc(d / 3.f) : 0.f;
                total += row[tap];
            }
            for(int tap = 0; tap < 6; ++tap)
                row[tap] /= total;
        }
        row[6] = static_cast<float>(base);
    }
    if(!axis.id)
        glGenTextures(1, &axis.id);
    glBindTexture(GL_TEXTURE_2D, axis.id);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA32F, 2, target, 0, GL_RGBA, GL_FLOAT,
                 rows.data());
    if(glGetError() != GL_NO_ERROR)
        return false;
    axis.source = source;
    axis.target = target;
    axis.sampling = sampling;
    return true;
}

bool AndroidFrameGpu::Render(const aether_frame_output_source &source,
                             aether_frame_output_plan plan, [[maybe_unused]] bool &enhanced_frame) {
    auto draw = [&](Program &program, const char *mode, GLuint input,
                    aether_frame_output_size size,
                    const AxisTexture *weights = nullptr,
                    bool vertical = false) {
        if(!program.id) {
            program.id = MakeProgram(mode);
            if(!program.id)
                return false;
            program.output_size =
                glGetUniformLocation(program.id, "outputSize");
            glUseProgram(program.id);
            program.vertical = glGetUniformLocation(program.id, "vertical");
            glUniform1i(glGetUniformLocation(program.id, "weights"), 1);
        }
        glUseProgram(program.id);
        if(weights) {
            glActiveTexture(GL_TEXTURE1);
            glBindTexture(GL_TEXTURE_2D, weights->id);
            glUniform1i(program.vertical, vertical);
            glActiveTexture(GL_TEXTURE0);
        }
        glBindTexture(GL_TEXTURE_2D, input);
        glUniform2f(program.output_size, static_cast<float>(size.width),
                    static_cast<float>(size.height));
        glViewport(0, 0, size.width, size.height);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        return glGetError() == GL_NO_ERROR;
    };
    glDisable(GL_DITHER);
    BindTexture(source_texture_, uploaded_size_, source.size);
    glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
    if(source.stride_bytes % 4 == 0 && source.stride_bytes / 4 <= INT32_MAX) {
        glPixelStorei(GL_UNPACK_ROW_LENGTH,
                      static_cast<GLint>(source.stride_bytes / 4));
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, source.size.width,
                        source.size.height, GL_RGBA, GL_UNSIGNED_BYTE,
                        source.pixels);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
    } else {
        for(uint32_t y = 0; y < source.size.height; ++y)
            glTexSubImage2D(GL_TEXTURE_2D, 0, 0, y, source.size.width, 1,
                            GL_RGBA, GL_UNSIGNED_BYTE,
                            source.pixels + y * source.stride_bytes);
    }
    GLuint input = source_texture_;
    auto input_size = source.size;
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    const auto enhanced = effects_.Apply(input, source.size, plan.intermediate);
    if(enhanced) {
        enhanced_frame = true;
        input = enhanced;
        input_size = plan.intermediate;
    }
    if(plan.sampling != AETHER_FRAME_OUTPUT_BICUBIC && plan.sampling != AETHER_FRAME_OUTPUT_LANCZOS) {
        if(!enhanced) return false;
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        return draw(present_, "#define PRESENT\n", input, plan.output) &&
            eglSwapBuffers(display_, surface_) == EGL_TRUE;
    }
#endif
    if(!SameSize(input_size, plan.intermediate)) {
        BindTexture(intermediate_texture_, intermediate_size_,
                    plan.intermediate);
        if(!framebuffer_)
            glGenFramebuffers(1, &framebuffer_);
        glBindFramebuffer(GL_FRAMEBUFFER, framebuffer_);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0,
                               GL_TEXTURE_2D, intermediate_texture_, 0);
        if(glCheckFramebufferStatus(GL_FRAMEBUFFER) !=
               GL_FRAMEBUFFER_COMPLETE ||
           !draw(linear_, "#define LINEAR\n", input,
                 plan.intermediate))
            return false;
        input = intermediate_texture_;
    }
    if(!PrepareAxis(x_weights_, plan.intermediate.width, plan.output.width,
                    plan.sampling) ||
       !PrepareAxis(y_weights_, plan.intermediate.height, plan.output.height,
                    plan.sampling))
        return false;
    const aether_frame_output_size horizontal{ plan.output.width,
                                               plan.intermediate.height };
    BindTexture(horizontal_texture_, horizontal_size_, horizontal, GL_RGBA16F);
    if(!framebuffer_)
        glGenFramebuffers(1, &framebuffer_);
    glBindFramebuffer(GL_FRAMEBUFFER, framebuffer_);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                           horizontal_texture_, 0);
    if(glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
        return false;
    const bool cubic = plan.sampling == AETHER_FRAME_OUTPUT_BICUBIC;
    auto &program = cubic ? bicubic_ : lanczos_;
    const auto mode = cubic ? "#define CUBIC\n" : "";
    if(!draw(program, mode, input, horizontal, &x_weights_))
        return false;
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    return draw(program, mode, horizontal_texture_, plan.output, &y_weights_,
                true) &&
        eglSwapBuffers(display_, surface_) == EGL_TRUE;
}

AndroidFrameGpu::Result
AndroidFrameGpu::Draw(JNIEnv *env, jobject surface,
                      const aether_frame_output_source &source,
                      aether_frame_output_plan plan, bool *enhanced_frame) {
    if(enhanced_frame) *enhanced_frame = false;
    plan.sampling = aether_frame_output_fallback_sampling(plan.sampling);
    const bool advanced = plan.sampling == AETHER_FRAME_OUTPUT_BICUBIC ||
        plan.sampling == AETHER_FRAME_OUTPUT_LANCZOS;
    bool compute = false;
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    compute = effects_.Requested(source.size, plan.intermediate);
#endif
    if(!surface || !source.pixels || !source.size.width ||
       !source.size.height || source.size.width > source.stride_bytes / 4 ||
       source.size.height > source.byte_count / source.stride_bytes ||
       (!advanced && !compute))
        return Result::use_cpu;
    const std::unique_ptr<ANativeWindow, decltype(&ANativeWindow_release)>
        window(ANativeWindow_fromSurface(env, surface), ANativeWindow_release);
    if(!window ||
       (window.get() == failed_window_ && SameSize(failed_size_, plan.output)))
        return Result::use_cpu;
    if(failed_window_) {
        ANativeWindow_release(failed_window_);
        failed_window_ = nullptr;
    }
    const PreviousEgl previous;
    const bool new_surface =
        window.get() != window_ || !SameSize(surface_size_, plan.output);
    const bool connected = Connect(window.get(), plan.output, advanced, compute);
    EGLint width = 0, height = 0;
    const bool measured = connected &&
        eglQuerySurface(display_, surface_, EGL_WIDTH, &width) &&
        eglQuerySurface(display_, surface_, EGL_HEIGHT, &height);
    const bool mismatch = measured &&
        (width != static_cast<EGLint>(plan.output.width) ||
         height != static_cast<EGLint>(plan.output.height));
    bool enhanced = false;
    const bool posted = measured && !mismatch && Render(source, plan, enhanced);
    if(posted && new_surface) {
        __android_log_print(
            ANDROID_LOG_INFO, "AetherFrameGpu", "GLES3 %s: %ux%u",
            reinterpret_cast<const char *>(glGetString(GL_RENDERER)),
            plan.output.width, plan.output.height);
    }
    const bool restored = previous.Restore(display_, context_);
    if(posted && restored) {
        if(enhanced_frame) *enhanced_frame = enhanced;
        resize_waits_ = 0;
        return Result::posted;
    }
#ifdef AETHER_FLUTTER_ANDROID_FRAME_EFFECTS
    if(measured && !mismatch && restored && !advanced && !effects_.Requested(source.size, plan.intermediate)) {
        Disconnect();
        return Result::use_cpu;
    }
#endif
    if(mismatch && restored) {
        // SurfaceProducer may still be replacing its ImageReader. Keep the
        // cached frame pending.
        if(++resize_waits_ <= 3)
            return Result::wait_for_surface;
        Disconnect();
        return Result::use_cpu;
    }
    __android_log_print(ANDROID_LOG_WARN, "AetherFrameGpu",
                        "Falling back to CPU for %ux%u surface",
                        plan.output.width, plan.output.height);
    if(context_ != EGL_NO_CONTEXT && eglGetCurrentContext() == context_)
        eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE,
                       EGL_NO_CONTEXT);
    if(!restored)
        previous.Restore(display_, context_);
    Reset(); // EGL must release the BufferQueue producer before
             // ANativeWindow_lock takes over.
    ANativeWindow_acquire(window.get());
    failed_window_ = window.get();
    failed_size_ = plan.output;
    return Result::use_cpu;
}
