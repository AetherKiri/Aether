#include "gles_gpu.h"
#include "host_shaders.h"

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <android/log.h>

#include <algorithm>
#include <array>
#include <cstring>
#include <limits>
#include <mutex>
#include <optional>
#include <string_view>
#include <unordered_map>
#include <vector>

namespace aetherkiri::mages {
namespace {

struct ShaderStage {
    const char *canonical;
    const char *name;
    const char *source;
    uint32_t uniform_bytes;
    uint32_t vertex_stride;
    std::array<const char *, 4> samplers;
};

#include "gles_shaders.inc"

class Context {
    // Bindings are serialized by Access. Publish only a complete EGL pair.
    void EnsureCreated() {
        if (context_ != EGL_NO_CONTEXT) return;
        const auto display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
        if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr)) return;
        constexpr EGLint config_attributes[] = {
            EGL_SURFACE_TYPE, EGL_PBUFFER_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
        };
        EGLConfig config;
        EGLint count = 0;
        if (!eglChooseConfig(display, config_attributes, &config, 1, &count) || !count) return;
        constexpr EGLint surface_attributes[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
        const auto surface = eglCreatePbufferSurface(display, config, surface_attributes);
        if (surface == EGL_NO_SURFACE) return;
        constexpr EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        const auto previous_api = eglQueryAPI();
        EGLContext context = EGL_NO_CONTEXT;
        if (eglBindAPI(EGL_OPENGL_ES_API)) {
            context = eglCreateContext(display, config, EGL_NO_CONTEXT, context_attributes);
            eglBindAPI(previous_api);
        }
        if (context == EGL_NO_CONTEXT) {
            eglDestroySurface(display, surface);
            __android_log_print(ANDROID_LOG_ERROR, "AetherMages", "Could not create the Impacto GLES context");
            return;
        }
        display_ = display;
        surface_ = surface;
        context_ = context;
    }

public:
    ~Context() {
        if (context_ != EGL_NO_CONTEXT) eglDestroyContext(display_, context_);
        if (surface_ != EGL_NO_SURFACE) eglDestroySurface(display_, surface_);
        // Flutter and other native providers may use the same default display.
    }

    class Binding {
    public:
        explicit Binding(Context &context)
            : previous_display_(eglGetCurrentDisplay()), previous_context_(eglGetCurrentContext()),
              previous_draw_(eglGetCurrentSurface(EGL_DRAW)),
              previous_read_(eglGetCurrentSurface(EGL_READ)), previous_api_(eglQueryAPI()) {
            context.EnsureCreated();
            if (context.context_ == EGL_NO_CONTEXT || !eglBindAPI(EGL_OPENGL_ES_API)) return;
            display_ = context.display_;
            bound_ = eglMakeCurrent(display_, context.surface_, context.surface_, context.context_);
            if (!bound_) eglBindAPI(previous_api_);
        }
        ~Binding() {
            if (!bound_) return;
            if (previous_context_ == EGL_NO_CONTEXT) {
                eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
                eglBindAPI(previous_api_);
            } else {
                eglBindAPI(previous_api_);
                eglMakeCurrent(previous_display_, previous_draw_, previous_read_, previous_context_);
            }
        }
        bool valid() const { return bound_; }

    private:
        EGLDisplay display_ = EGL_NO_DISPLAY;
        EGLDisplay previous_display_;
        EGLContext previous_context_;
        EGLSurface previous_draw_;
        EGLSurface previous_read_;
        EGLenum previous_api_;
        bool bound_ = false;
    };

private:
    EGLDisplay display_ = EGL_NO_DISPLAY;
    EGLSurface surface_ = EGL_NO_SURFACE;
    EGLContext context_ = EGL_NO_CONTEXT;
};

struct Texture {
    GLuint color = 0;
    GLuint depth = 0;
    GLsizei width = 0;
    GLsizei height = 0;
};

GLuint Compile(GLenum type, const ShaderStage &stage) {
    const GLuint shader = glCreateShader(type);
    if (!shader) return 0;
    glShaderSource(shader, 1, &stage.source, nullptr);
    glCompileShader(shader);
    GLint compiled = 0;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
    if (compiled) return shader;

    char log[1024]{};
    glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
    __android_log_print(ANDROID_LOG_ERROR, "AetherMages", "%s: %s", stage.name, log);
    glDeleteShader(shader);
    return 0;
}

GLuint LinkProgram(const ShaderStage &vertex, const ShaderStage &fragment) {
    const GLuint vs = Compile(GL_VERTEX_SHADER, vertex);
    const GLuint fs = Compile(GL_FRAGMENT_SHADER, fragment);
    const GLuint program = vs && fs ? glCreateProgram() : 0;
    if (program) {
        glAttachShader(program, vs);
        glAttachShader(program, fs);
        glLinkProgram(program);
    }
    if (vs) glDeleteShader(vs);
    if (fs) glDeleteShader(fs);
    if (!program) return 0;

    GLint linked = 0;
    glGetProgramiv(program, GL_LINK_STATUS, &linked);
    if (!linked) {
        char log[1024]{};
        glGetProgramInfoLog(program, sizeof(log), nullptr, log);
        __android_log_print(ANDROID_LOG_ERROR, "AetherMages", "%s / %s: %s", vertex.name, fragment.name, log);
        glDeleteProgram(program);
        return 0;
    }
    glUseProgram(program);
    const auto block = glGetUniformBlockIndex(program, "Params");
    if (block != GL_INVALID_INDEX) glUniformBlockBinding(program, block, 0);
    for (unsigned unit = 0; unit < vertex.samplers.size(); ++unit) {
        for (const char *name : {vertex.samplers[unit], fragment.samplers[unit]}) {
            if (name) glUniform1i(glGetUniformLocation(program, name), static_cast<GLint>(unit));
        }
    }
    return program;
}

template <const auto &Stages>
const ShaderStage *FindShader(std::string_view canonical) {
    static const auto index = [] {
        std::unordered_map<std::string_view, const ShaderStage *> entries;
        for (const auto &stage : Stages) entries.emplace(stage.canonical, &stage);
        return entries;
    }();
    const auto found = index.find(canonical);
    return found != index.end() ? found->second : nullptr;
}

class Renderer {
public:
    bool Initialize() {
        if (initialized_) return true;
        glGetIntegerv(GL_MAX_TEXTURE_SIZE, &max_size_);
        glGenFramebuffers(1, &read_fbo_);
        glGenFramebuffers(1, &draw_fbo_);
        glGenVertexArrays(1, &vao_);
        glGenBuffers(1, &vertices_);
        glGenBuffers(1, &uniforms_);
        glGenSamplers(samplers_.size(), samplers_.data());
        for (size_t index = 0; index < samplers_.size(); ++index) {
            const auto sampler = samplers_[index];
            const auto wrap = index == 0 ? GL_CLAMP_TO_EDGE : GL_REPEAT;
            glSamplerParameteri(sampler, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
            glSamplerParameteri(sampler, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glSamplerParameteri(sampler, GL_TEXTURE_WRAP_S, wrap);
            glSamplerParameteri(sampler, GL_TEXTURE_WRAP_T, wrap);
        }
        // Impacto's shaders keep screen row 0 at GL row 0. Reverse the
        // winding convention to match the top-left Godot render targets.
        glFrontFace(GL_CW);
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        initialized_ = max_size_ > 0 && glGetError() == GL_NO_ERROR;
        return initialized_;
    }

    uint64_t Create(uint32_t width, uint32_t height, const void *pixels, uint32_t stride) {
        if (!width || !height || width > uint32_t(max_size_) || height > uint32_t(max_size_) ||
            (pixels && stride < size_t(width) * 4)) return 0;
        Texture texture = MakeTexture(static_cast<GLsizei>(width), static_cast<GLsizei>(height));
        const bool loaded = pixels ? Upload(texture, pixels, stride) : Clear(texture, 0);
        if (!loaded) {
            Delete(texture);
            return 0;
        }
        const auto id = ++last_texture_;
        textures_.emplace(id, texture);
        return id;
    }

    void Release(uint64_t id) {
        auto texture = textures_.find(id);
        if (texture == textures_.end()) return;
        Delete(texture->second);
        textures_.erase(texture);
    }

    bool Update(uint64_t id, const void *pixels, uint32_t stride) {
        auto *texture = Get(id);
        return texture && Upload(*texture, pixels, stride);
    }

    bool Clear(uint64_t id, uint32_t rgba) {
        auto *texture = Get(id);
        return texture && Clear(*texture, rgba);
    }

    bool Copy(uint64_t destination, uint64_t source, uint32_t width, uint32_t height) {
        auto *to = Get(destination);
        auto *from = Get(source);
        if (!to || !from || !width || !height || width > uint32_t(std::min(to->width, from->width)) ||
            height > uint32_t(std::min(to->height, from->height))) return false;
        return destination == source || Copy(*to, *from, static_cast<GLsizei>(width), static_cast<GLsizei>(height));
    }

    bool Read(uint64_t id, void *pixels, size_t size, uint32_t stride) {
        auto *texture = Get(id);
        if (!texture || !pixels) return false;
        const auto row_bytes = size_t(texture->width) * 4;
        if (stride < row_bytes || size < row_bytes + size_t(stride) * (texture->height - 1)) return false;
        Attach(GL_READ_FRAMEBUFFER, read_fbo_, *texture);
        if (stride % 4) {
            std::vector<uint8_t> packed(row_bytes * texture->height);
            glReadPixels(0, 0, texture->width, texture->height, GL_RGBA, GL_UNSIGNED_BYTE, packed.data());
            if (glGetError() != GL_NO_ERROR) return false;
            auto *output = static_cast<uint8_t *>(pixels);
            for (int row = 0; row < texture->height; ++row) {
                std::memcpy(output + size_t(row) * stride, packed.data() + size_t(row) * row_bytes, row_bytes);
            }
            return true;
        }
        glPixelStorei(GL_PACK_ROW_LENGTH, static_cast<GLint>(stride / 4));
        glReadPixels(0, 0, texture->width, texture->height, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
        glPixelStorei(GL_PACK_ROW_LENGTH, 0);
        return glGetError() == GL_NO_ERROR;
    }

    bool Draw(const impacto_host_gpu_draw_t *request) {
        if (!request || request->struct_size < sizeof(*request) || !request->vertex_source ||
            !request->fragment_source || !request->vertices || !request->uniforms || !request->vertex_count ||
            request->vertex_count % 3 || request->blend > 4 || request->cull > 2 ||
            request->vertex_count > uint32_t(std::numeric_limits<GLsizei>::max())) return false;
        auto *target = Get(request->target);
        const auto *vertex = FindShader<kVertexShaders>(request->vertex_source);
        const auto *fragment = FindShader<kFragmentShaders>(request->fragment_source);
        if (!target || !vertex || !fragment) return false;
        const auto uniform_bytes = std::max(vertex->uniform_bytes, fragment->uniform_bytes);
        if (request->uniform_bytes < uniform_bytes ||
            size_t(request->vertex_count) * vertex->vertex_stride != request->vertex_float_count) return false;

        const int left = std::clamp(request->clip[0], 0, target->width);
        const int top = std::clamp(request->clip[1], 0, target->height);
        const int right = std::clamp(request->clip[2], 0, target->width);
        const int bottom = std::clamp(request->clip[3], 0, target->height);
        if (left >= right || top >= bottom) return true;

        const auto program = Program(*vertex, *fragment);
        if (!program || !BindTextures(*request, *vertex, *fragment, *target)) return false;
        const bool new_depth = request->depth_test && !target->depth;
        if (new_depth) {
            glGenRenderbuffers(1, &target->depth);
            glBindRenderbuffer(GL_RENDERBUFFER, target->depth);
            glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH_COMPONENT24, target->width, target->height);
        }
        Attach(GL_DRAW_FRAMEBUFFER, draw_fbo_, *target, request->depth_test != 0);
        if (request->depth_test && (new_depth || request->clear_depth)) {
            constexpr GLfloat clear = 1.0f;
            glDisable(GL_SCISSOR_TEST);
            glDepthMask(GL_TRUE);
            glClearBufferfv(GL_DEPTH, 0, &clear);
        }

        glUseProgram(program);
        glViewport(0, 0, target->width, target->height);
        glEnable(GL_SCISSOR_TEST);
        glScissor(left, top, right - left, bottom - top);
        ConfigureRaster(*request);
        BindVertices(*request, vertex->vertex_stride);
        glBindBuffer(GL_UNIFORM_BUFFER, uniforms_);
        glBufferData(GL_UNIFORM_BUFFER, uniform_bytes, request->uniforms, GL_STREAM_DRAW);
        glBindBufferBase(GL_UNIFORM_BUFFER, 0, uniforms_);
        glDrawArrays(GL_TRIANGLES, 0, static_cast<GLsizei>(request->vertex_count));
        return glGetError() == GL_NO_ERROR;
    }

    Context context;
    std::mutex mutex;
    uint64_t last_batch = 0;

private:
    static Texture MakeTexture(GLsizei width, GLsizei height) {
        Texture texture{0, 0, width, height};
        glGenTextures(1, &texture.color);
        glBindTexture(GL_TEXTURE_2D, texture.color);
        glTexStorage2D(GL_TEXTURE_2D, 1, GL_RGBA8, width, height);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        return texture;
    }

    static void Delete(Texture &texture) {
        glDeleteRenderbuffers(1, &texture.depth);
        glDeleteTextures(1, &texture.color);
        texture = {};
    }

    static void Attach(GLenum binding, GLuint framebuffer, const Texture &texture, bool with_depth = false) {
        glBindFramebuffer(binding, framebuffer);
        glFramebufferTexture2D(binding, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture.color, 0);
        if (binding == GL_DRAW_FRAMEBUFFER) {
            glFramebufferRenderbuffer(binding, GL_DEPTH_ATTACHMENT, GL_RENDERBUFFER, with_depth ? texture.depth : 0);
        }
    }

    Texture *Get(uint64_t id) {
        const auto found = textures_.find(id);
        return found != textures_.end() ? &found->second : nullptr;
    }

    static bool Upload(const Texture &texture, const void *pixels, uint32_t stride) {
        const auto row_bytes = size_t(texture.width) * 4;
        if (!pixels || stride < row_bytes) return false;
        glBindTexture(GL_TEXTURE_2D, texture.color);
        if (stride % 4) {
            auto *source = static_cast<const uint8_t *>(pixels);
            for (int row = 0; row < texture.height; ++row) {
                glTexSubImage2D(GL_TEXTURE_2D, 0, 0, row, texture.width, 1, GL_RGBA, GL_UNSIGNED_BYTE,
                                source + size_t(row) * stride);
            }
        } else {
            glPixelStorei(GL_UNPACK_ROW_LENGTH, static_cast<GLint>(stride / 4));
            glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, texture.width, texture.height, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
            glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
        }
        return glGetError() == GL_NO_ERROR;
    }

    bool Clear(const Texture &texture, uint32_t rgba) const {
        Attach(GL_DRAW_FRAMEBUFFER, draw_fbo_, texture);
        glDisable(GL_SCISSOR_TEST);
        const auto channel = [rgba](int shift) { return float((rgba >> shift) & 255) / 255.0f; };
        const GLfloat color[] = {channel(24), channel(16), channel(8), channel(0)};
        glClearBufferfv(GL_COLOR, 0, color);
        return glGetError() == GL_NO_ERROR;
    }

    bool Copy(const Texture &to, const Texture &from, GLsizei width, GLsizei height) const {
        Attach(GL_READ_FRAMEBUFFER, read_fbo_, from);
        Attach(GL_DRAW_FRAMEBUFFER, draw_fbo_, to);
        glDisable(GL_SCISSOR_TEST);
        glBlitFramebuffer(0, 0, width, height, 0, 0, width, height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
        return glGetError() == GL_NO_ERROR;
    }

    GLuint Program(const ShaderStage &vertex, const ShaderStage &fragment) {
        constexpr auto fragments = sizeof(kFragmentShaders) / sizeof(kFragmentShaders[0]);
        const auto key = size_t(&vertex - kVertexShaders) * fragments + size_t(&fragment - kFragmentShaders);
        const auto stored = programs_.find(key);
        if (stored != programs_.end()) return stored->second;
        const auto program = LinkProgram(vertex, fragment);
        programs_.emplace(key, program);
        return program;
    }

    bool BindTextures(const impacto_host_gpu_draw_t &request, const ShaderStage &vertex,
                      const ShaderStage &fragment, const Texture &target) {
        std::array<GLuint, 4> inputs{};
        bool snapshot = false;
        for (size_t slot = 0; slot < inputs.size(); ++slot) {
            if (!vertex.samplers[slot] && !fragment.samplers[slot]) continue;
            const auto *texture = Get(request.textures[slot]);
            if (!texture) return false;
            inputs[slot] = texture->color;
            snapshot |= texture == &target;
        }
        if (snapshot) {
            if (snapshot_.width != target.width || snapshot_.height != target.height) {
                Delete(snapshot_);
                snapshot_ = MakeTexture(target.width, target.height);
            }
            if (!Copy(snapshot_, target, target.width, target.height)) return false;
        }
        for (size_t slot = 0; slot < inputs.size(); ++slot) {
            const auto color = inputs[slot] == target.color ? snapshot_.color : inputs[slot];
            glActiveTexture(GL_TEXTURE0 + static_cast<GLenum>(slot));
            glBindTexture(GL_TEXTURE_2D, color);
            glBindSampler(static_cast<GLuint>(slot), samplers_[request.repeat != 0]);
        }
        return true;
    }

    static void ConfigureRaster(const impacto_host_gpu_draw_t &request) {
        if (request.depth_test) glEnable(GL_DEPTH_TEST);
        else glDisable(GL_DEPTH_TEST);
        glDepthMask(request.depth_write ? GL_TRUE : GL_FALSE);
        if (request.cull) {
            glEnable(GL_CULL_FACE);
            glCullFace(request.cull == 1 ? GL_BACK : GL_FRONT);
        } else {
            glDisable(GL_CULL_FACE);
        }
        if (request.blend == 3) {
            glDisable(GL_BLEND);
        } else {
            glEnable(GL_BLEND);
            glBlendFuncSeparate(request.blend == 2 ? GL_ONE : GL_SRC_ALPHA,
                                request.blend == 1 ? GL_ONE : GL_ONE_MINUS_SRC_ALPHA,
                                GL_ONE, request.blend == 2 || request.blend == 4 ? GL_ONE_MINUS_SRC_ALPHA : GL_ONE);
        }
    }

    void BindVertices(const impacto_host_gpu_draw_t &request, uint32_t stride) const {
        constexpr std::array<GLint, 5> sprite{2, 2, 4, 2, 0};
        constexpr std::array<GLint, 5> model{3, 3, 2, 4, 4};
        const auto &sizes = stride == 10 ? sprite : model;
        glBindVertexArray(vao_);
        glBindBuffer(GL_ARRAY_BUFFER, vertices_);
        glBufferData(GL_ARRAY_BUFFER, size_t(request.vertex_float_count) * sizeof(float), request.vertices, GL_STREAM_DRAW);
        size_t offset = 0;
        for (GLuint slot = 0; slot < sizes.size(); ++slot) {
            const auto size = sizes[slot];
            if (size != 0) {
                glEnableVertexAttribArray(slot);
                glVertexAttribPointer(slot, size, GL_FLOAT, GL_FALSE, static_cast<GLsizei>(stride * sizeof(float)),
                                      reinterpret_cast<const void *>(offset));
                offset += size_t(size) * sizeof(float);
            } else {
                glDisableVertexAttribArray(slot);
            }
        }
    }

    bool initialized_ = false;
    GLint max_size_ = 0;
    GLuint read_fbo_ = 0;
    GLuint draw_fbo_ = 0;
    GLuint vao_ = 0;
    GLuint vertices_ = 0;
    GLuint uniforms_ = 0;
    std::array<GLuint, 2> samplers_{};
    Texture snapshot_{};
    uint64_t last_texture_ = 0;
    std::unordered_map<uint64_t, Texture> textures_;
    std::unordered_map<size_t, GLuint> programs_;
};

Renderer &SharedRenderer() {
    static Renderer renderer;
    return renderer;
}

struct Access {
    explicit Access(Renderer &renderer) : lock(renderer.mutex), binding(renderer.context) {}
    std::unique_lock<std::mutex> lock;
    Context::Binding binding;
};

// Impacto renders in one engine-thread batch. The Flutter playback thread
// reads the result after the batch hands back the context.
thread_local std::optional<Access> batch;

template <typename Call>
auto WithRenderer(Call call) -> decltype(call(std::declval<Renderer &>())) {
    try {
        auto &renderer = SharedRenderer();
        if (batch) return call(renderer);
        Access access(renderer);
        if (access.binding.valid() && renderer.Initialize()) return call(renderer);
    } catch (const std::exception &error) {
        __android_log_print(ANDROID_LOG_ERROR, "AetherMages", "%s", error.what());
    }
    return {};
}

uint64_t BeginBatch() {
    if (batch) return 0;
    auto &renderer = SharedRenderer();
    batch.emplace(renderer);
    if (batch->binding.valid() && renderer.Initialize()) return ++renderer.last_batch;
    batch.reset();
    return 0;
}

int32_t EndBatch(uint64_t token) {
    if (!batch || token != SharedRenderer().last_batch) return 0;
    glFlush();
    const bool ok = glGetError() == GL_NO_ERROR;
    batch.reset();
    return ok;
}

}  // namespace

const impacto_host_gpu_callbacks_t *GlesGpuCallbacks() {
    static const impacto_host_gpu_callbacks_t callbacks{
        sizeof(impacto_host_gpu_callbacks_t), IMPACTO_HOST_GPU_API_VERSION,
        [](uint32_t w, uint32_t h, const void *p, uint32_t stride) {
            return WithRenderer([&](Renderer &r) { return r.Create(w, h, p, stride); });
        },
        [](uint64_t id) {
            WithRenderer([&](Renderer &r) { r.Release(id); return true; });
        },
        [](uint64_t id, const void *p, uint32_t stride) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Update(id, p, stride); });
        },
        [](uint64_t id, uint32_t rgba) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Clear(id, rgba); });
        },
        [](uint64_t dst, uint64_t src, uint32_t w, uint32_t h) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Copy(dst, src, w, h); });
        },
        [](uint64_t id, void *p, size_t size, uint32_t stride) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Read(id, p, size, stride); });
        },
        [](const impacto_host_gpu_draw_t *request) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Draw(request); });
        },
        BeginBatch, EndBatch, nullptr,
    };
    return WithRenderer([](Renderer &) { return &callbacks; });
}

}  // namespace aetherkiri::mages
