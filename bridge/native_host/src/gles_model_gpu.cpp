#include "gles_model_gpu.h"
#include "gles_model_shaders.h"
#include "gles_provider_fragment.h"

#include <EGL/eglext.h>
#include <GLES3/gl3.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <exception>
#include <limits>
#include <new>
#include <string_view>
#include <thread>
#include <unordered_map>
#include <vector>

namespace aether::native_host {
namespace {
thread_local GlesModelGpu *active_gpu = nullptr;
std::atomic<uint64_t> next_batch{1};
constexpr uint32_t kFragmentTextures = 8;
constexpr GLint kParameterVectors = 8;
constexpr size_t kFragmentSourceLimit = 256 * 1024;
constexpr size_t kFragmentPipelineLimit = 64;
constexpr uint32_t kArtemisSamplers = 16;

struct FragmentProgram {
    GLuint object = 0;
    std::array<GLint, kFragmentTextures> texture_locations;
    GLint parameters = -1;
    GLsizei parameter_count = 0;
};

struct ArtemisUniformType {
    uint32_t components = 0;
    void (*set_float)(GLint, GLsizei, const GLfloat *) = nullptr;
    void (*set_int)(GLint, GLsizei, const GLint *) = nullptr;
    bool boolean = false;
};

struct ArtemisSampler {
    std::string name;
    GLint location;
};

struct ArtemisConstant {
    std::string name;
    GLint location;
    GLsizei count;
    ArtemisUniformType type;
};

struct ArtemisFragmentProgram {
    GLuint object = 0;
    std::vector<ArtemisSampler> textures;
    std::vector<ArtemisConstant> constants;
    size_t value_count = 0;
};

struct Texture {
    GLuint object = 0;
    int width = 0;
    int height = 0;
};

struct TextureStore {
    std::unordered_map<uint64_t, Texture> textures;
    uint64_t next_handle = 1;
};

struct Vertex {
    float position[2];
    float source[2];
    float mask[2];
};

struct Mesh {
    uint64_t destination;
    uint64_t source;
    uint64_t mask;
    uint32_t triangle_count;
    const tTVPRect *clip;
    const tTVPPointD *destination_points;
    const tTVPPointD *source_points;
    const tTVPPointD *mask_points;
    float opacity;
    uint32_t mode;
    bool inverted_mask;
};

bool Fits(const Texture &texture, const tTVPRect &rect) {
    return !rect.is_empty() && rect.left >= 0 && rect.top >= 0 &&
           rect.right <= texture.width && rect.bottom <= texture.height;
}

tTVPRect Bounds(const Texture &texture) {
    return {0, 0, texture.width, texture.height};
}

void BindTarget(GLenum framebuffer_target, GLuint framebuffer, GLuint texture) {
    glBindFramebuffer(framebuffer_target, framebuffer);
    glFramebufferTexture2D(framebuffer_target, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, texture, 0);
}

void Blit(GLuint read_framebuffer, GLuint draw_framebuffer, const Texture &input,
          const Texture &target, const tTVPRect &src, const tTVPRect &dst) {
    BindTarget(GL_READ_FRAMEBUFFER, read_framebuffer, input.object);
    BindTarget(GL_DRAW_FRAMEBUFFER, draw_framebuffer, target.object);
    glBlitFramebuffer(src.left, src.top, src.right, src.bottom, dst.left, dst.top, dst.right,
                      dst.bottom, GL_COLOR_BUFFER_BIT, GL_NEAREST);
}

void DefineTexture(Texture &texture, int width, int height) {
    if (!texture.object) glGenTextures(1, &texture.object);
    glBindTexture(GL_TEXTURE_2D, texture.object);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
    texture.width = width;
    texture.height = height;
}

void Scissor(const tTVPRect &rect) {
    glScissor(rect.left, rect.top, rect.get_width(), rect.get_height());
    glEnable(GL_SCISSOR_TEST);
}

GLuint Compile(GLenum type, const char *source) {
    GLuint shader = glCreateShader(type);
    glShaderSource(shader, 1, &source, nullptr);
    glCompileShader(shader);
    GLint compiled = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &compiled);
    if (compiled) return shader;
    glDeleteShader(shader);
    return 0;
}

GLuint Link(const char *vertex_source, const char *fragment_source) {
    const GLuint vertex = Compile(GL_VERTEX_SHADER, vertex_source);
    const GLuint fragment = Compile(GL_FRAGMENT_SHADER, fragment_source);
    GLuint program = 0;
    if (vertex && fragment) {
        program = glCreateProgram();
        glAttachShader(program, vertex);
        glAttachShader(program, fragment);
        glLinkProgram(program);
        GLint linked = GL_FALSE;
        glGetProgramiv(program, GL_LINK_STATUS, &linked);
        if (!linked) {
            glDeleteProgram(program);
            program = 0;
        }
    }
    glDeleteShader(vertex);
    glDeleteShader(fragment);
    return program;
}

bool BindFragmentInterface(FragmentProgram &program) {
    GLint uniform_blocks = 0;
    glGetProgramiv(program.object, GL_ACTIVE_UNIFORM_BLOCKS, &uniform_blocks);
    if (uniform_blocks != 0) return false;

    GLint uniforms = 0;
    glGetProgramiv(program.object, GL_ACTIVE_UNIFORMS, &uniforms);
    program.texture_locations.fill(-1);
    for (GLint index = 0; index < uniforms; ++index) {
        char name[32]{};
        GLsizei name_size = 0;
        GLint count = 0;
        GLenum type = 0;
        glGetActiveUniform(program.object, index, sizeof(name), &name_size, &count, &type, name);
        const std::string_view uniform(name, name_size);
        if (type == GL_FLOAT_VEC4 && count >= 1 && count <= kParameterVectors && uniform == "parameters[0]") {
            program.parameters = glGetUniformLocation(program.object, name);
            program.parameter_count = count;
        } else if (type == GL_SAMPLER_2D && count == 1 && uniform.size() == 8 &&
                   uniform.substr(0, 7) == "texture" && uniform[7] >= '0' && uniform[7] <= '7') {
            program.texture_locations[uniform[7] - '0'] = glGetUniformLocation(program.object, name);
        } else {
            return false;
        }
    }
    return true;
}

ArtemisUniformType ReflectArtemisType(GLenum type) {
    switch (type) {
    case GL_FLOAT: return {1, glUniform1fv};
    case GL_FLOAT_VEC2: return {2, glUniform2fv};
    case GL_FLOAT_VEC3: return {3, glUniform3fv};
    case GL_FLOAT_VEC4: return {4, glUniform4fv};
    case GL_INT: return {1, nullptr, glUniform1iv};
    case GL_INT_VEC2: return {2, nullptr, glUniform2iv};
    case GL_INT_VEC3: return {3, nullptr, glUniform3iv};
    case GL_INT_VEC4: return {4, nullptr, glUniform4iv};
    case GL_BOOL: return {1, nullptr, glUniform1iv, true};
    case GL_BOOL_VEC2: return {2, nullptr, glUniform2iv, true};
    case GL_BOOL_VEC3: return {3, nullptr, glUniform3iv, true};
    case GL_BOOL_VEC4: return {4, nullptr, glUniform4iv, true};
    case GL_FLOAT_MAT2:
        return {4, [](GLint location, GLsizei count, const GLfloat *values) {
            glUniformMatrix2fv(location, count, GL_FALSE, values);
        }};
    case GL_FLOAT_MAT3:
        return {9, [](GLint location, GLsizei count, const GLfloat *values) {
            glUniformMatrix3fv(location, count, GL_FALSE, values);
        }};
    case GL_FLOAT_MAT4:
        return {16, [](GLint location, GLsizei count, const GLfloat *values) {
            glUniformMatrix4fv(location, count, GL_FALSE, values);
        }};
    default: return {};
    }
}

bool ReflectArtemisInterface(ArtemisFragmentProgram &program) {
    GLint uniform_blocks = 0;
    glGetProgramiv(program.object, GL_ACTIVE_UNIFORM_BLOCKS, &uniform_blocks);
    if (uniform_blocks != 0) return false;

    GLint uniforms = 0;
    GLint max_name = 0;
    glGetProgramiv(program.object, GL_ACTIVE_UNIFORMS, &uniforms);
    glGetProgramiv(program.object, GL_ACTIVE_UNIFORM_MAX_LENGTH, &max_name);
    std::vector<char> buffer(max_name);
    for (GLint index = 0; index < uniforms; ++index) {
        GLsizei name_size = 0;
        GLsizei count = 0;
        GLenum type = 0;
        glGetActiveUniform(program.object, index, max_name, &name_size, &count, &type, buffer.data());
        const auto location = glGetUniformLocation(program.object, buffer.data());
        if (location < 0 || count < 1) return false;
        std::string name(buffer.data(), name_size);
        const bool is_array = name.size() >= 3 && name.compare(name.size() - 3, 3, "[0]") == 0;
        if (is_array) name.resize(name.size() - 3);
        if (name.find_first_of(".[") != std::string::npos) return false;

        if (type == GL_SAMPLER_2D) {
            if (is_array || count != 1 || program.textures.size() == kArtemisSamplers) return false;
            program.textures.push_back({std::move(name), location});
        } else {
            const auto traits = ReflectArtemisType(type);
            if (!traits.components) return false;
            program.value_count = std::max(program.value_count, static_cast<size_t>(count) * traits.components);
            program.constants.push_back({std::move(name), location, count, traits});
        }
    }
    return true;
}

using ArtemisRequest = engine_runtime_fragment_shader_request_v1_t;
using ArtemisImage = engine_runtime_shader_image_v1_t;

uint32_t ArtemisImageStride(const ArtemisImage &image) {
    return image.stride_bytes ? image.stride_bytes : image.width * 4;
}

bool ValidArtemisImage(const ArtemisImage &image, uint32_t maximum_texture_size) {
    return image.pixels_rgba && image.width && image.height && image.width <= maximum_texture_size &&
        image.height <= maximum_texture_size && ArtemisImageStride(image) >= image.width * 4 &&
        image.pixels_size / image.height >= ArtemisImageStride(image);
}

bool ValidArtemisRequest(const ArtemisRequest *request, uint32_t maximum_texture_size) {
    if (!request || request->struct_size < sizeof(*request) ||
        request->api_version != ENGINE_RUNTIME_FRAGMENT_SHADER_API_VERSION || !request->fragment_source_utf8 ||
        !request->output_pixels_rgba || !ValidArtemisImage(request->foreground, maximum_texture_size) ||
        request->output_pixels_size / request->foreground.height < request->foreground.width * 4 ||
        (request->mask.pixels_rgba && !ValidArtemisImage(request->mask, maximum_texture_size)) ||
        (request->texture_count && !request->textures) || (request->constant_count && !request->constants)) return false;
    for (uint32_t i = 0; i < request->texture_count; ++i) {
        if (!request->textures[i].name_utf8 || !ValidArtemisImage(request->textures[i].image, maximum_texture_size))
            return false;
    }
    for (uint32_t i = 0; i < request->constant_count; ++i) {
        if (!request->constants[i].name_utf8 ||
            (request->constants[i].value_count && !request->constants[i].values)) return false;
    }
    return true;
}

const ArtemisImage *ResolveArtemisTexture(const ArtemisRequest &request, const std::string &name) {
    if (name == "textureFore") return &request.foreground;
    if (name == "textureMask") return &request.mask;
    for (uint32_t i = 0; i < request.texture_count; ++i) {
        if (name == request.textures[i].name_utf8) return &request.textures[i].image;
    }
    return nullptr;
}

void BindArtemisConstants(const ArtemisFragmentProgram &program, const ArtemisRequest &request,
                          std::vector<GLfloat> &floats, std::vector<GLint> &integers) {
    const float color[] = {((request.color_multiply >> 16) & 255u) / 255.0f,
        ((request.color_multiply >> 8) & 255u) / 255.0f, (request.color_multiply & 255u) / 255.0f};
    for (const auto &uniform : program.constants) {
        const float *values = nullptr;
        size_t supplied = 0;
        if (uniform.name == "alpha") {
            values = &request.alpha;
            supplied = 1;
        } else if (uniform.name == "colorMultiply") {
            values = color;
            supplied = std::size(color);
        } else if (uniform.name != "maskTransitionVague" && uniform.name != "maskTransitionStep") {
            for (uint32_t i = 0; i < request.constant_count; ++i) {
                if (uniform.name == request.constants[i].name_utf8) {
                    values = request.constants[i].values;
                    supplied = request.constants[i].value_count;
                    break;
                }
            }
        }
        const size_t expected = static_cast<size_t>(uniform.count) * uniform.type.components;
        for (size_t i = 0; i < expected; ++i) {
            const float value = i < supplied && std::isfinite(values[i]) ? values[i] : 0.0f;
            if (uniform.type.set_float) {
                floats[i] = value;
            } else {
                integers[i] = uniform.type.boolean ? GLint(value != 0.0f) :
                    static_cast<GLint>(std::clamp<double>(value, std::numeric_limits<GLint>::min(),
                                                          std::numeric_limits<GLint>::max()));
            }
        }
        if (uniform.type.set_float) {
            uniform.type.set_float(uniform.location, uniform.count, floats.data());
        } else {
            uniform.type.set_int(uniform.location, uniform.count, integers.data());
        }
    }
}

struct ArtemisDrawTextures {
    Texture target;
    std::array<Texture, kArtemisSamplers> inputs;

    ~ArtemisDrawTextures() {
        std::array<GLuint, kArtemisSamplers + 1> objects{target.object};
        for (size_t i = 0; i < inputs.size(); ++i) objects[i + 1] = inputs[i].object;
        glDeleteTextures(objects.size(), objects.data());
    }
};

bool StorePoint(float (&out)[2], const tTVPPointD &point) {
    constexpr double limit = std::numeric_limits<float>::max();
    if (!std::isfinite(point.x) || !std::isfinite(point.y) ||
        std::abs(point.x) > limit || std::abs(point.y) > limit) return false;
    out[0] = static_cast<float>(point.x);
    out[1] = static_cast<float>(point.y);
    return true;
}
} // namespace

struct GlesModelGpu::Impl {
    explicit Impl(Profile selected_profile) : profile(selected_profile) {}

    const std::thread::id owner = std::this_thread::get_id();
    const Profile profile;
    std::recursive_mutex context_mutex;
    EGLDisplay display = EGL_NO_DISPLAY;
    EGLSurface surface = EGL_NO_SURFACE;
    EGLContext context = EGL_NO_CONTEXT;
    GLuint image_framebuffer = 0;
    GLuint mesh_framebuffer = 0;
    GLuint snapshot_framebuffer = 0;
    GLuint stencil = 0;
    GLuint program = 0;
    GLuint filter_program = 0;
    GLuint fragment_sampler = 0;
    GLuint vertices = 0;
    GLuint vertex_array = 0;
    GLint maximum_texture_size = 0;
    Texture snapshot;
    Texture fragment_missing_input;
    TextureStore storage;
    TextureStore *store = &storage;
    std::vector<Vertex> vertex_data;
    uint64_t batch_token = 0;
    std::unordered_map<std::string, FragmentProgram> fragments;
    std::unordered_map<std::string, ArtemisFragmentProgram> artemis_fragments;

    ~Impl() {
        assert(std::this_thread::get_id() == owner);
        // The context owns its GL objects. The display can also belong to
        // Flutter or another provider, so leave its initialization intact.
        if (context != EGL_NO_CONTEXT) eglDestroyContext(display, context);
        if (surface != EGL_NO_SURFACE) eglDestroySurface(display, surface);
    }

    bool InitializeContext(EGLDisplay shared_display = EGL_NO_DISPLAY, EGLContext shared_context = EGL_NO_CONTEXT) {
        display = shared_display;
        if (display == EGL_NO_DISPLAY) {
            display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
            if (display == EGL_NO_DISPLAY || !eglInitialize(display, nullptr, nullptr)) return false;
        }
        const EGLint pixel_format[] = {
            EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT_KHR,
            EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8, EGL_ALPHA_SIZE, 8, EGL_NONE,
        };
        const EGLint surface_attributes[] = {EGL_WIDTH, 1, EGL_HEIGHT, 1, EGL_NONE};
        const EGLint context_attributes[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
        EGLConfig config;
        EGLint config_count = 0;
        if (!eglChooseConfig(display, pixel_format, &config, 1, &config_count) || config_count != 1) return false;
        surface = eglCreatePbufferSurface(display, config, surface_attributes);
        if (surface == EGL_NO_SURFACE) return false;
        const EGLenum previous_api = eglQueryAPI();
        if (!eglBindAPI(EGL_OPENGL_ES_API)) return false;
        context = eglCreateContext(display, config, shared_context, context_attributes);
        eglBindAPI(previous_api);
        return context != EGL_NO_CONTEXT;
    }

    bool InitializeProgram() {
        program = Link(kGlesModelVertexShader, kGlesModelFragmentShader);
        if (!program) return false;

        glUseProgram(program);
        glUniform1i(glGetUniformLocation(program, "source_texture"), 0);
        glUniform1i(glGetUniformLocation(program, "target_before_draw"), 1);
        glUniform1i(glGetUniformLocation(program, "mask_texture"), 2);
        glUniform1i(glGetUniformLocation(program, "key_positive_mask"), profile == Profile::Cubism);
        glGenFramebuffers(1, &image_framebuffer);
        glGenFramebuffers(1, &mesh_framebuffer);
        glGenFramebuffers(1, &snapshot_framebuffer);
        glGenRenderbuffers(1, &stencil);
        glGenBuffers(1, &vertices);
        glGenVertexArrays(1, &vertex_array);
        glBindVertexArray(vertex_array);
        glBindBuffer(GL_ARRAY_BUFFER, vertices);
        const size_t offsets[] = {offsetof(Vertex, position), offsetof(Vertex, source), offsetof(Vertex, mask)};
        for (GLuint attribute = 0; attribute < 3; ++attribute) {
            glEnableVertexAttribArray(attribute);
            glVertexAttribPointer(attribute, 2, GL_FLOAT, GL_FALSE, sizeof(Vertex),
                                  reinterpret_cast<const void *>(offsets[attribute]));
        }
        glGetIntegerv(GL_MAX_TEXTURE_SIZE, &maximum_texture_size);
        glPixelStorei(GL_PACK_ALIGNMENT, 1);
        glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        return maximum_texture_size > 0 && glGetError() == GL_NO_ERROR;
    }

    uint64_t CreateTexture(uint32_t width, uint32_t height, const void *pixels, uint32_t stride) {
        if (!width || !height || width > static_cast<uint32_t>(maximum_texture_size) ||
            height > static_cast<uint32_t>(maximum_texture_size)) return 0;
        Texture texture;
        DefineTexture(texture, static_cast<int>(width), static_cast<int>(height));
        if (glGetError() == GL_NO_ERROR &&
            (pixels ? Update(texture, pixels, stride, Bounds(texture)) : Clear(texture, 0, Bounds(texture)))) {
            const uint64_t handle = store->next_handle++;
            store->textures.emplace(handle, texture);
            return handle;
        }
        glDeleteTextures(1, &texture.object);
        return 0;
    }

    void DeleteTexture(uint64_t handle) {
        auto texture = store->textures.find(handle);
        if (texture == store->textures.end()) return;
        glDeleteTextures(1, &texture->second.object);
        store->textures.erase(texture);
    }

    static bool Update(const Texture &texture, const void *pixels, uint32_t stride, const tTVPRect &rect) {
        if (!pixels || !Fits(texture, rect) || stride < static_cast<uint32_t>(rect.get_width()) * 4) return false;
        glBindTexture(GL_TEXTURE_2D, texture.object);
        if (stride % 4 == 0) {
            glPixelStorei(GL_UNPACK_ROW_LENGTH, stride / 4);
            glTexSubImage2D(GL_TEXTURE_2D, 0, rect.left, rect.top, rect.get_width(), rect.get_height(),
                           GL_RGBA, GL_UNSIGNED_BYTE, pixels);
            glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
        } else {
            const auto *input = static_cast<const uint8_t *>(pixels);
            for (int row = 0; row < rect.get_height(); ++row) {
                glTexSubImage2D(GL_TEXTURE_2D, 0, rect.left, rect.top + row, rect.get_width(), 1,
                               GL_RGBA, GL_UNSIGNED_BYTE, input + static_cast<size_t>(row) * stride);
            }
        }
        return glGetError() == GL_NO_ERROR;
    }

    bool Clear(const Texture &texture, uint32_t rgba, const tTVPRect &rect) const {
        if (!Fits(texture, rect)) return false;
        BindTarget(GL_FRAMEBUFFER, image_framebuffer, texture.object);
        Scissor(rect);
        glClearColor((rgba & 255u) / 255.0f, ((rgba >> 8) & 255u) / 255.0f,
                     ((rgba >> 16) & 255u) / 255.0f, (rgba >> 24) / 255.0f);
        glClear(GL_COLOR_BUFFER_BIT);
        glDisable(GL_SCISSOR_TEST);
        return glGetError() == GL_NO_ERROR;
    }

    bool Read(const Texture &texture, void *pixels, size_t capacity, uint32_t stride) const {
        const size_t row_bytes = static_cast<size_t>(texture.width) * 4;
        if (!pixels || stride < row_bytes || capacity < row_bytes ||
            (capacity - row_bytes) / stride < static_cast<size_t>(texture.height - 1)) return false;
        BindTarget(GL_FRAMEBUFFER, image_framebuffer, texture.object);
        if (stride % 4 == 0) {
            glPixelStorei(GL_PACK_ROW_LENGTH, stride / 4);
            glReadPixels(0, 0, texture.width, texture.height, GL_RGBA, GL_UNSIGNED_BYTE, pixels);
            glPixelStorei(GL_PACK_ROW_LENGTH, 0);
        } else {
            auto *output = static_cast<uint8_t *>(pixels);
            for (int row = 0; row < texture.height; ++row) {
                glReadPixels(0, row, texture.width, 1, GL_RGBA, GL_UNSIGNED_BYTE,
                             output + static_cast<size_t>(row) * stride);
            }
        }
        return glGetError() == GL_NO_ERROR;
    }

    bool Copy(uint64_t dst, uint64_t src, const tTVPRect *dst_rect, const tTVPRect *src_rect) const {
        const auto target = store->textures.find(dst);
        const auto input = store->textures.find(src);
        if (dst == src || !dst_rect || !src_rect || target == store->textures.end() ||
            input == store->textures.end() || !Fits(target->second, *dst_rect) ||
            !Fits(input->second, *src_rect) || dst_rect->get_width() != src_rect->get_width() ||
            dst_rect->get_height() != src_rect->get_height()) return false;
        Blit(image_framebuffer, snapshot_framebuffer, input->second, target->second, *src_rect, *dst_rect);
        return glGetError() == GL_NO_ERROR;
    }

    bool FilterImage(uint64_t dst, uint64_t src, uint64_t coefficients, const tTVPRect *dst_rect,
                     const tTVPRect *src_rect, const tTVPRect *coefficients_rect, uint32_t mode, int taps) {
        const bool convolution = mode == TVP_GODOT_GPU_BLEND_CONVOLVE_RGBA;
        if (convolution ? taps < 1 || taps > 64 : mode != TVP_GODOT_GPU_BLEND_COLOR_MATRIX_RGBA || taps != 0)
            return false;
        const auto &textures = store->textures;
        const auto target = textures.find(dst);
        const auto input = textures.find(src);
        const auto kernel = textures.find(coefficients);
        if (dst == src || dst == coefficients || !dst_rect || !src_rect || !coefficients_rect ||
            target == textures.end() || input == textures.end() || kernel == textures.end() ||
            !Fits(target->second, *dst_rect) || !Fits(input->second, *src_rect) ||
            !Fits(kernel->second, *coefficients_rect) || dst_rect->get_width() != src_rect->get_width() ||
            dst_rect->get_height() != src_rect->get_height() ||
            coefficients_rect->get_width() != (convolution ? taps : 5) ||
            coefficients_rect->get_height() != (convolution ? 3 : 4)) return false;
        if (!filter_program) {
            filter_program = Link(kGlesFilterVertexShader, kGlesImageFilterFragmentShader);
            if (!filter_program) return false;
        }

        BindTarget(GL_FRAMEBUFFER, image_framebuffer, target->second.object);
        glViewport(dst_rect->left, dst_rect->top, dst_rect->get_width(), dst_rect->get_height());
        glUseProgram(filter_program);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, input->second.object);
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, kernel->second.object);
        glUniform1i(glGetUniformLocation(filter_program, "source_texture"), 0);
        glUniform1i(glGetUniformLocation(filter_program, "coefficients_texture"), 1);
        glUniform2i(glGetUniformLocation(filter_program, "source_offset"),
                    src_rect->left - dst_rect->left, src_rect->top - dst_rect->top);
        glUniform2i(glGetUniformLocation(filter_program, "coefficients_origin"),
                    coefficients_rect->left, coefficients_rect->top);
        glUniform1i(glGetUniformLocation(filter_program, "taps"), taps);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        glActiveTexture(GL_TEXTURE0);
        glUseProgram(program);
        return glGetError() == GL_NO_ERROR;
    }

    const FragmentProgram *FindOrCompileFragment(std::string source) {
        const auto found = fragments.find(source);
        if (found != fragments.end()) return &found->second;
        FragmentProgram fragment;
        const auto translated = WrapGlesProviderFragment(source);
        fragment.object = Link(kGlesFilterVertexShader, translated.c_str());
        if (!fragment.object) return nullptr;
        if (!BindFragmentInterface(fragment)) {
            glDeleteProgram(fragment.object);
            return nullptr;
        }

        if (fragments.size() == kFragmentPipelineLimit) {
            const auto evicted = fragments.begin();
            glDeleteProgram(evicted->second.object);
            fragments.erase(evicted);
        }
        return &fragments.emplace(std::move(source), fragment).first->second;
    }

    const ArtemisFragmentProgram *FindOrCompileArtemisFragment(std::string source) {
        const auto found = artemis_fragments.find(source);
        if (found != artemis_fragments.end()) return &found->second;
        const auto translated = WrapGlesArtemisFragment(source);
        ArtemisFragmentProgram fragment;
        fragment.object = Link(kGlesFilterVertexShader, translated.c_str());
        if (!fragment.object) return nullptr;
        try {
            if (ReflectArtemisInterface(fragment)) {
                if (artemis_fragments.size() == kFragmentPipelineLimit) {
                    const auto evicted = artemis_fragments.begin();
                    glDeleteProgram(evicted->second.object);
                    artemis_fragments.erase(evicted);
                }
                return &artemis_fragments.emplace(std::move(source), std::move(fragment)).first->second;
            }
        } catch (...) {
            glDeleteProgram(fragment.object);
            throw;
        }
        glDeleteProgram(fragment.object);
        return nullptr;
    }

    bool InitializeFragmentSampling() {
        if (fragment_sampler) return true;
        constexpr uint8_t black[]{0, 0, 0, 255};
        DefineTexture(fragment_missing_input, 1, 1);
        glGenSamplers(1, &fragment_sampler);
        glSamplerParameteri(fragment_sampler, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glSamplerParameteri(fragment_sampler, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glSamplerParameteri(fragment_sampler, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glSamplerParameteri(fragment_sampler, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        if (Update(fragment_missing_input, black, sizeof(black), Bounds(fragment_missing_input))) return true;
        glDeleteSamplers(1, &fragment_sampler);
        glDeleteTextures(1, &fragment_missing_input.object);
        fragment_sampler = 0;
        fragment_missing_input = {};
        return false;
    }

    bool ApplyFragment(uint64_t dst, const uint64_t *sources, uint32_t source_count,
                       const char *fragment_utf8, const float *constants, uint32_t constant_count) {
        std::array<float, kParameterVectors * 4> values{};
        if (profile != Profile::Advhd || !sources || source_count == 0 || source_count > kFragmentTextures ||
            !fragment_utf8 || constant_count > values.size() || (constant_count && !constants)) return false;
        const size_t length = strnlen(fragment_utf8, kFragmentSourceLimit + 1);
        if (!length || length > kFragmentSourceLimit) return false;
        const auto target = store->textures.find(dst);
        if (target == store->textures.end()) return false;
        std::array<GLuint, kFragmentTextures> inputs{};
        for (uint32_t i = 0; i < source_count; ++i) {
            const auto texture = store->textures.find(sources[i]);
            if (texture == store->textures.end() || sources[i] == dst) return false;
            inputs[i] = texture->second.object;
        }
        for (uint32_t i = 0; i < constant_count; ++i) {
            if (!std::isfinite(constants[i])) return false;
            values[i] = constants[i];
        }
        const auto *pipeline = FindOrCompileFragment(std::string(fragment_utf8, length));
        if (!pipeline || !InitializeFragmentSampling()) return false;

        BindTarget(GL_FRAMEBUFFER, image_framebuffer, target->second.object);
        glViewport(0, 0, target->second.width, target->second.height);
        glUseProgram(pipeline->object);
        for (uint32_t i = 0; i < kFragmentTextures; ++i) {
            if (pipeline->texture_locations[i] < 0) continue;
            glActiveTexture(GL_TEXTURE0 + i);
            glBindTexture(GL_TEXTURE_2D, i < source_count ? inputs[i] : fragment_missing_input.object);
            glBindSampler(i, fragment_sampler);
            glUniform1i(pipeline->texture_locations[i], i);
        }
        if (pipeline->parameters >= 0) glUniform4fv(pipeline->parameters, pipeline->parameter_count, values.data());
        glDrawArrays(GL_TRIANGLES, 0, 3);
        for (uint32_t i = 0; i < kFragmentTextures; ++i) {
            if (pipeline->texture_locations[i] >= 0) glBindSampler(i, 0);
        }
        glActiveTexture(GL_TEXTURE0);
        glUseProgram(program);
        return glGetError() == GL_NO_ERROR;
    }

    engine_result_t ApplyArtemisFragment(const ArtemisRequest &request, std::string source) {
        const auto *pipeline = FindOrCompileArtemisFragment(std::move(source));
        if (!pipeline) return ENGINE_RESULT_NOT_SUPPORTED;
        if (!InitializeFragmentSampling()) return ENGINE_RESULT_INTERNAL_ERROR;

        std::vector<GLfloat> floats(pipeline->value_count);
        std::vector<GLint> integers(pipeline->value_count);
        ArtemisDrawTextures textures;
        DefineTexture(textures.target, request.foreground.width, request.foreground.height);
        if (glGetError() != GL_NO_ERROR) return ENGINE_RESULT_INTERNAL_ERROR;
        for (uint32_t i = 0; i < pipeline->textures.size(); ++i) {
            const auto *image = ResolveArtemisTexture(request, pipeline->textures[i].name);
            if (!image || !image->pixels_rgba) continue;
            auto &texture = textures.inputs[i];
            DefineTexture(texture, image->width, image->height);
            if (!Update(texture, image->pixels_rgba, ArtemisImageStride(*image), Bounds(texture))) {
                return ENGINE_RESULT_INTERNAL_ERROR;
            }
        }

        BindTarget(GL_FRAMEBUFFER, image_framebuffer, textures.target.object);
        glViewport(0, 0, textures.target.width, textures.target.height);
        glClearColor(0, 0, 0, 0);
        glClear(GL_COLOR_BUFFER_BIT);
        glUseProgram(pipeline->object);
        for (uint32_t i = 0; i < pipeline->textures.size(); ++i) {
            const auto &texture = textures.inputs[i];
            glActiveTexture(GL_TEXTURE0 + i);
            glBindTexture(GL_TEXTURE_2D, texture.object ? texture.object : fragment_missing_input.object);
            glBindSampler(i, fragment_sampler);
            glUniform1i(pipeline->textures[i].location, i);
        }
        BindArtemisConstants(*pipeline, request, floats, integers);
        glDrawArrays(GL_TRIANGLES, 0, 3);
        for (uint32_t i = 0; i < pipeline->textures.size(); ++i) glBindSampler(i, 0);
        glActiveTexture(GL_TEXTURE0);
        glUseProgram(program);
        return Read(textures.target, request.output_pixels_rgba, request.output_pixels_size,
                    request.foreground.width * 4) ? ENGINE_RESULT_OK : ENGINE_RESULT_INTERNAL_ERROR;
    }

    bool Draw(const Mesh &mesh) {
        const auto &textures = store->textures;
        const auto destination = textures.find(mesh.destination);
        const auto source = textures.find(mesh.source);
        const auto mask = textures.find(mesh.mask);
        if (destination == textures.end() || source == textures.end() || mesh.destination == mesh.source ||
            (mesh.mask && (mask == textures.end() || mesh.destination == mesh.mask)) ||
            !mesh.destination_points || !mesh.source_points || (mesh.mask && !mesh.mask_points) ||
            !mesh.triangle_count || mesh.triangle_count > std::numeric_limits<GLsizei>::max() / 3u ||
            !std::isfinite(mesh.opacity)) return false;
        constexpr uint32_t tvp_alpha = TVP_GODOT_GPU_TRIANGLE_TVP_BLEND | TVP_GODOT_GPU_BLEND_ALPHA;
        if (mesh.mask && (mesh.mode == tvp_alpha || mesh.mode == TVP_GODOT_GPU_BLEND_MASK_WRITE)) return false;
        if (mesh.mode != TVP_GODOT_GPU_BLEND_MASK_WRITE && mesh.mode != tvp_alpha &&
            mesh.mode != TVP_GODOT_GPU_TRIANGLE_SCREEN_ADD_ALPHA &&
            ((mesh.mode & 0xffu) > 15 || (mesh.mode >> 8) > 4)) return false;

        const Texture &target = destination->second;
        tTVPRect clip = Bounds(target);
        if (mesh.clip) {
            clip.left = std::max(clip.left, mesh.clip->left);
            clip.top = std::max(clip.top, mesh.clip->top);
            clip.right = std::min(clip.right, mesh.clip->right);
            clip.bottom = std::min(clip.bottom, mesh.clip->bottom);
        }
        if (clip.is_empty()) return true;
        const auto vertex_count = static_cast<GLsizei>(mesh.triangle_count * 3u);
        vertex_data.assign(vertex_count, Vertex{});
        for (GLsizei i = 0; i < vertex_count; ++i) {
            auto &vertex = vertex_data[i];
            if (!StorePoint(vertex.position, mesh.destination_points[i]) ||
                !StorePoint(vertex.source, mesh.source_points[i]) ||
                (mesh.mask && !StorePoint(vertex.mask, mesh.mask_points[i]))) return false;
        }

        if (snapshot.width != target.width || snapshot.height != target.height) {
            DefineTexture(snapshot, target.width, target.height);
            glBindRenderbuffer(GL_RENDERBUFFER, stencil);
            glRenderbufferStorage(GL_RENDERBUFFER, GL_STENCIL_INDEX8, target.width, target.height);
        }
        Blit(image_framebuffer, snapshot_framebuffer, target, snapshot, clip, clip);

        BindTarget(GL_FRAMEBUFFER, mesh_framebuffer, target.object);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_STENCIL_ATTACHMENT, GL_RENDERBUFFER, stencil);
        glViewport(0, 0, target.width, target.height);
        Scissor(clip);
        // An ArtMesh contributes once per pixel even if its triangles overlap.
        glClearStencil(0);
        glStencilMask(0xff);
        glClear(GL_STENCIL_BUFFER_BIT);
        glEnable(GL_STENCIL_TEST);
        glStencilFunc(GL_EQUAL, 0, 0xff);
        glStencilOp(GL_KEEP, GL_KEEP, GL_INCR);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, source->second.object);
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, snapshot.object);
        glActiveTexture(GL_TEXTURE2);
        glBindTexture(GL_TEXTURE_2D, mesh.mask ? mask->second.object : source->second.object);
        glActiveTexture(GL_TEXTURE0);
        glUniform2f(glGetUniformLocation(program, "target_size"), target.width, target.height);
        glUniform1i(glGetUniformLocation(program, "blend_flags"), static_cast<GLint>(mesh.mode));
        glUniform1i(glGetUniformLocation(program, "mask_mode"), mesh.mask ? (mesh.inverted_mask ? 2 : 1) : 0);
        glUniform1f(glGetUniformLocation(program, "opacity"), std::round(std::clamp(mesh.opacity, 0.0f, 1.0f) * 255) / 255);
        glBufferData(GL_ARRAY_BUFFER, vertex_data.size() * sizeof(Vertex), vertex_data.data(), GL_STREAM_DRAW);
        glDrawArrays(GL_TRIANGLES, 0, vertex_count);
        glDisable(GL_STENCIL_TEST);
        glDisable(GL_SCISSOR_TEST);
        return glGetError() == GL_NO_ERROR;
    }

    uint64_t BeginBatch() {
        if (batch_token) return 0;
        // Commands are already ordered by GLES. The token keeps the public
        // batch scope and lets EndBatch submit them together.
        batch_token = next_batch.fetch_add(1, std::memory_order_relaxed);
        return batch_token;
    }

    bool EndBatch(uint64_t token) {
        if (!token || token != batch_token) return false;
        batch_token = 0;
        glFlush();
        return glGetError() == GL_NO_ERROR;
    }

    void FinishStartup() const {
        // These objects are visible to the shared context but private to this
        // renderer. Keep only the game textures in the shared store.
        glDeleteProgram(program);
        glDeleteProgram(filter_program);
        for (const auto &fragment : fragments) glDeleteProgram(fragment.second.object);
        for (const auto &fragment : artemis_fragments) glDeleteProgram(fragment.second.object);
        glDeleteSamplers(1, &fragment_sampler);
        glDeleteTextures(1, &fragment_missing_input.object);
        glDeleteBuffers(1, &vertices);
        glDeleteRenderbuffers(1, &stencil);
        glDeleteTextures(1, &snapshot.object);
        glFinish();
    }
};

GlesModelGpu::GlesModelGpu(Profile profile) : impl_(std::make_unique<Impl>(profile)) {}
GlesModelGpu::~GlesModelGpu() { assert(active_gpu != this); }

std::unique_ptr<GlesModelGpu> GlesModelGpu::Create(Profile profile) {
    auto gpu = std::unique_ptr<GlesModelGpu>(new GlesModelGpu(profile));
    if (!gpu->impl_->InitializeContext()) return nullptr;
    Scope scope(gpu.get());
    if (!scope || !gpu->impl_->InitializeProgram()) return nullptr;
    return gpu;
}

GlesModelGpu::Scope::Scope(GlesModelGpu *gpu, Access access) {
    if (!gpu || (access == Access::Owner && gpu->impl_->owner != std::this_thread::get_id())) return;
    context_lock_ = std::unique_lock(gpu->impl_->context_mutex);
    if (gpu->impl_->owner != std::this_thread::get_id()) {
        // Keep each pbuffer and context on the thread that creates it. Both
        // contexts see the same texture names, while their FBOs and bindings
        // stay local to each thread.
        try {
            startup_gpu_.reset(new GlesModelGpu(gpu->impl_->profile));
        } catch (const std::bad_alloc &) {
            return;
        }
        auto &startup = *startup_gpu_->impl_;
        startup.store = gpu->impl_->store;
        if (!startup.InitializeContext(gpu->impl_->display, gpu->impl_->context)) return;
        gpu = startup_gpu_.get();
    }
    previous_display_ = eglGetCurrentDisplay();
    previous_context_ = eglGetCurrentContext();
    previous_draw_ = eglGetCurrentSurface(EGL_DRAW);
    previous_read_ = eglGetCurrentSurface(EGL_READ);
    previous_api_ = eglQueryAPI();
    const auto &impl = *gpu->impl_;
    if (!eglBindAPI(EGL_OPENGL_ES_API) || !eglMakeCurrent(impl.display, impl.surface, impl.surface, impl.context)) {
        eglBindAPI(previous_api_);
        return;
    }
    previous_gpu_ = active_gpu;
    active_gpu = gpu_ = gpu;
    if (startup_gpu_ && !startup_gpu_->impl_->InitializeProgram()) Leave();
}

GlesModelGpu::Scope::~Scope() { Leave(); }

void GlesModelGpu::Scope::Leave() {
    if (!gpu_) return;
    assert(active_gpu == gpu_);
    if (startup_gpu_) startup_gpu_->impl_->FinishStartup();
    if (previous_context_ == EGL_NO_CONTEXT || previous_api_ != EGL_OPENGL_ES_API) {
        eglMakeCurrent(gpu_->impl_->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
    }
    eglBindAPI(previous_api_);
    if (previous_context_ != EGL_NO_CONTEXT) {
        eglMakeCurrent(previous_display_, previous_draw_, previous_read_, previous_context_);
    }
    active_gpu = previous_gpu_;
    gpu_ = nullptr;
}

const TVPGodotGpuBridgeCallbacks *GlesModelGpu::Callbacks() {
    if (!active_gpu) return nullptr;
    static const auto callbacks = [] {
        TVPGodotGpuBridgeCallbacks result{};
        result.create_rgba = [](uint32_t width, uint32_t height, const void *pixels, uint32_t stride) -> uint64_t {
            return active_gpu ? active_gpu->impl_->CreateTexture(width, height, pixels, stride) : 0;
        };
        result.release_texture = [](uint64_t texture) {
            if (active_gpu) active_gpu->impl_->DeleteTexture(texture);
        };
        result.update_rgba = [](uint64_t handle, const void *pixels, uint32_t stride, const tTVPRect *rect) {
            if (!active_gpu) return false;
            const auto &textures = active_gpu->impl_->store->textures;
            const auto texture = textures.find(handle);
            return texture != textures.end() && Impl::Update(texture->second, pixels, stride,
                                                             rect ? *rect : Bounds(texture->second));
        };
        result.clear_rgba = [](uint64_t handle, uint32_t color, const tTVPRect *rect) {
            if (!active_gpu) return false;
            const auto &impl = *active_gpu->impl_;
            const auto &textures = impl.store->textures;
            const auto texture = textures.find(handle);
            return texture != textures.end() && impl.Clear(texture->second, color,
                                                          rect ? *rect : Bounds(texture->second));
        };
        result.copy_rect = [](uint64_t dst, uint64_t src, const tTVPRect *dst_rect, const tTVPRect *src_rect) {
            return active_gpu && active_gpu->impl_->Copy(dst, src, dst_rect, src_rect);
        };
        result.draw_triangles = [](uint64_t target, uint64_t source, uint32_t count, const tTVPRect *clip,
                                   const tTVPPointD *dst, const tTVPPointD *src, float opacity, uint32_t mode) {
            return active_gpu && active_gpu->impl_->Draw({target, source, 0, count, clip, dst, src, nullptr,
                                                          opacity, mode, false});
        };
        result.draw_masked_triangles = [](uint64_t target, uint64_t source, uint64_t mask, uint32_t count,
                                          const tTVPRect *clip, const tTVPPointD *dst, const tTVPPointD *src,
                                          const tTVPPointD *mask_points, float opacity, uint32_t mode, bool inverted) {
            return active_gpu && mask && active_gpu->impl_->Draw({target, source, mask, count, clip, dst, src,
                                                                  mask_points, opacity, mode, inverted});
        };
        result.blend_rect2 = [](uint64_t dst, uint64_t src, uint64_t coefficients, const tTVPRect *dst_rect,
                                const tTVPRect *src_rect, const tTVPRect *coefficient_rect,
                                uint32_t mode, int taps, uint32_t) {
            return active_gpu && active_gpu->impl_->FilterImage(dst, src, coefficients, dst_rect, src_rect,
                                                                 coefficient_rect, mode, taps);
        };
        result.read_rgba = [](uint64_t handle, void *pixels, size_t capacity, uint32_t stride) {
            if (!active_gpu) return false;
            const auto &impl = *active_gpu->impl_;
            const auto &textures = impl.store->textures;
            const auto texture = textures.find(handle);
            return texture != textures.end() && impl.Read(texture->second, pixels, capacity, stride);
        };
        result.flush = [] {
            if (!active_gpu) return false;
            glFlush();
            return glGetError() == GL_NO_ERROR;
        };
        return result;
    }();
    return &callbacks;
}

const TVPGodotGpuBatchCallbacks *GlesModelGpu::BatchCallbacks() {
    if (!active_gpu) return nullptr;
    static const TVPGodotGpuBatchCallbacks callbacks{
        sizeof(TVPGodotGpuBatchCallbacks), TVP_GODOT_GPU_BATCH_CALLBACKS_ABI_VERSION,
        []() -> uint64_t { return active_gpu ? active_gpu->impl_->BeginBatch() : 0; },
        [](uint64_t token) { return active_gpu && active_gpu->impl_->EndBatch(token); },
    };
    return &callbacks;
}

const TVPGodotGpuFilterCallbacks *GlesModelGpu::FragmentCallbacks() {
    if (!active_gpu || active_gpu->impl_->profile != Profile::Advhd) return nullptr;
    static const TVPGodotGpuFilterCallbacks callbacks{
        sizeof(TVPGodotGpuFilterCallbacks), TVP_GODOT_GPU_FILTER_CALLBACKS_ABI_VERSION,
        [](uint64_t dst, const uint64_t *sources, uint32_t source_count,
           const char *fragment_utf8, const float *constants, uint32_t constant_count) {
            return active_gpu && active_gpu->impl_->ApplyFragment(dst, sources, source_count, fragment_utf8,
                                                                  constants, constant_count);
        },
    };
    return &callbacks;
}

engine_runtime_fragment_shader_host_v1_t GlesModelGpu::ArtemisFragmentHost() {
    return {sizeof(engine_runtime_fragment_shader_host_v1_t), ENGINE_RUNTIME_FRAGMENT_SHADER_API_VERSION, nullptr,
        [](void *, const ArtemisRequest *request, char *error, uint32_t error_size) {
            const auto fail = [=](engine_result_t result, const char *message) {
                if (error && error_size) std::snprintf(error, error_size, "%s", message);
                return result;
            };
            if (!active_gpu || active_gpu->impl_->profile != Profile::Cubism) {
                return fail(ENGINE_RESULT_NOT_SUPPORTED, "Artemis GLES shader renderer is unavailable");
            }
            auto &impl = *active_gpu->impl_;
            if (!ValidArtemisRequest(request, impl.maximum_texture_size)) {
                return fail(ENGINE_RESULT_INVALID_ARGUMENT, "invalid Artemis shader ABI request");
            }
            const auto length = strnlen(request->fragment_source_utf8, kFragmentSourceLimit + 1);
            if (!length || length > kFragmentSourceLimit) {
                return fail(ENGINE_RESULT_INVALID_ARGUMENT, "invalid Artemis shader source size");
            }
            try {
                const auto result = impl.ApplyArtemisFragment(*request, std::string(request->fragment_source_utf8, length));
                if (result == ENGINE_RESULT_NOT_SUPPORTED) {
                    return fail(result, "GLES could not compile the Artemis fragment shader");
                }
                if (result == ENGINE_RESULT_OK) return result;
            } catch (const std::exception &) {
                // Keep allocation and shader normalization failures inside the host callback.
            }
            return fail(ENGINE_RESULT_INTERNAL_ERROR, "GLES could not execute the Artemis fragment shader");
        }};
}

} // namespace aether::native_host
