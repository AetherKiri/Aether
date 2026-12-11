#include "frame_effects.h"

#include <android/log.h>
#include <algorithm>
#include <utility>

namespace {
using namespace aether::frame_effects;

bool SameSize(aether_frame_output_size a, aether_frame_output_size b) {
    return a.width == b.width && a.height == b.height;
}

std::string GlesSource(const char *source) {
    if (!source) return {};
    std::string glsl(source);
    const auto newline = glsl.find('\n');
    if (newline == std::string::npos || glsl.compare(0, newline, "#version 450") != 0) return {};
    glsl.replace(0, newline, "#version 310 es\nprecision highp float;\nprecision highp int;\nprecision highp image2D;\nprecision highp sampler2D;");
    const std::string descriptor_set = "set = 0, ";
    for (auto i = glsl.find(descriptor_set); i != std::string::npos; i = glsl.find(descriptor_set, i))
        glsl.erase(i, descriptor_set.size());
    // GLES image load/store supports RGBA16F. NNEDI3 uses only the red FP16 lane.
    const std::string red_image = "layout(r16f,";
    for (auto i = glsl.find(red_image); i != std::string::npos; i = glsl.find(red_image, i))
        glsl.replace(i, red_image.size(), "layout(rgba16f,");
    return glsl;
}

GLuint OutputSlot(const FrameEffectDispatch &dispatch) {
#ifdef AETHERINTERNAL_ENABLE_NEURAL_FRAME_EFFECTS
    return static_cast<GLuint>(dispatch.output_binding);
#else
    return static_cast<GLuint>(dispatch.inputs.size());
#endif
}

GLuint InputSlot(std::size_t index, GLuint output_slot) {
    return static_cast<GLuint>(index) + (index >= output_slot ? 1u : 0u);
}
} // namespace

void AndroidFrameEffects::Configure(std::string kind, std::string mode, std::vector<std::string> chain) {
    kind_ = std::move(kind);
    mode_ = std::move(mode);
    chain_ = std::move(chain);
    enabled_ = PlanFrameEffects({1, 1}, {1, 1}, kind_, mode_, chain_).has_value();
    dirty_ = true;
    failed_ = false;
}

bool AndroidFrameEffects::Requested(aether_frame_output_size source, aether_frame_output_size target) const {
    return enabled_ && !unavailable_ &&
        (!failed_ || !SameSize(source, source_size_) || !SameSize(target, target_size_));
}

void AndroidFrameEffects::ContextDestroyed() {
    programs_.clear();
    scratch_.clear();
    stages_.clear();
    nearest_sampler_ = sampled_units_ = output_ = 0;
    dirty_ = true;
    unavailable_ = failed_ = false;
}

void AndroidFrameEffects::ClearStages() {
    stages_.clear();
    for (const auto &texture : scratch_) glDeleteTextures(1, &texture.id);
    scratch_.clear();
    sampled_units_ = output_ = 0;
}

GLuint AndroidFrameEffects::Program(const char *glsl) {
    auto known = programs_.find(glsl);
    if (known != programs_.end()) return known->second;
    const auto source = GlesSource(glsl);
    if (source.empty()) return 0;
    const char *text = source.c_str();
    const GLuint shader = glCreateShader(GL_COMPUTE_SHADER);
    glShaderSource(shader, 1, &text, nullptr);
    glCompileShader(shader);
    GLint ok = GL_FALSE;
    glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
    GLuint program = 0;
    if (ok) {
        program = glCreateProgram();
        glAttachShader(program, shader);
        glLinkProgram(program);
        glGetProgramiv(program, GL_LINK_STATUS, &ok);
        if (!ok) {
            glDeleteProgram(program);
            program = 0;
        }
    }
    glDeleteShader(shader);
    programs_.emplace(glsl, program);
    if (!program) __android_log_print(ANDROID_LOG_WARN, "AetherFrameGpu",
                                      "GLES frame enhancement shader unavailable");
    return program;
}

GLuint AndroidFrameEffects::Allocate(const FrameEffectTexture &texture, GLenum format) {
    GLuint id = 0;
    glGenTextures(1, &id);
    glBindTexture(GL_TEXTURE_2D, id);
    glTexStorage2D(GL_TEXTURE_2D, 1, format, texture.size.width, texture.size.height);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
#ifdef AETHERINTERNAL_ENABLE_NEURAL_FRAME_EFFECTS
    if (texture.initial_data) {
        // Each lookup-table row is tightly packed RGBA16F (eight bytes per texel).
        const uint64_t expected = uint64_t(texture.size.width) * texture.size.height * 8;
        if (texture.format != FixedFrameFormat::Rgba16Float || texture.initial_size != expected) {
            glDeleteTextures(1, &id);
            return 0;
        }
        GLint previous_row_length = 0;
        glGetIntegerv(GL_UNPACK_ROW_LENGTH, &previous_row_length);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, 0);
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, texture.size.width, texture.size.height,
                        GL_RGBA, GL_HALF_FLOAT, texture.initial_data);
        glPixelStorei(GL_UNPACK_ROW_LENGTH, previous_row_length);
    }
#endif
    if (glGetError() == GL_NO_ERROR) return id;
    glDeleteTextures(1, &id);
    return 0;
}

bool AndroidFrameEffects::Prepare(aether_frame_output_size source, aether_frame_output_size target) {
    GLint major = 0, minor = 0;
    glGetIntegerv(GL_MAJOR_VERSION, &major);
    glGetIntegerv(GL_MINOR_VERSION, &minor);
    unavailable_ = major < 3 || (major == 3 && minor < 1);
    if (unavailable_) {
        __android_log_print(ANDROID_LOG_INFO, "AetherFrameGpu", "Frame effects unavailable on GLES %d.%d", major, minor);
        return false;
    }
    const auto plan = PlanFrameEffects({source.width, source.height}, {target.width, target.height},
                                       kind_, mode_, chain_);
    if (!plan || plan->dispatches.empty()) return false;

    GLint image_units = 0, compute_images = 0, sampler_units = 0, compute_samplers = 0;
    glGetIntegerv(GL_MAX_IMAGE_UNITS, &image_units);
    glGetIntegerv(GL_MAX_COMPUTE_IMAGE_UNIFORMS, &compute_images);
    glGetIntegerv(GL_MAX_COMBINED_TEXTURE_IMAGE_UNITS, &sampler_units);
    glGetIntegerv(GL_MAX_COMPUTE_TEXTURE_IMAGE_UNITS, &compute_samplers);
    for (const auto &dispatch : plan->dispatches) {
        // Binding indices span both resource kinds; GLES has separate per-stage counts.
        const auto output_slot = OutputSlot(dispatch);
        if (output_slot > dispatch.inputs.size() || output_slot >= static_cast<GLuint>(image_units)) return false;
        GLint sampled = 0, images = 1;
        for (std::size_t i = 0; i < dispatch.inputs.size(); ++i) {
            const auto slot = InputSlot(i, output_slot);
            if (dispatch.inputs[i].sampled) {
                if (slot >= static_cast<GLuint>(sampler_units)) return false;
                ++sampled;
                sampled_units_ = std::max(sampled_units_, slot + 1);
            } else {
                if (slot >= static_cast<GLuint>(image_units)) return false;
                ++images;
            }
        }
        if (sampled > compute_samplers || images > compute_images) return false;
    }
    if (sampled_units_ && !nearest_sampler_) {
        glGenSamplers(1, &nearest_sampler_);
        glSamplerParameteri(nearest_sampler_, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
        glSamplerParameteri(nearest_sampler_, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
        glSamplerParameteri(nearest_sampler_, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glSamplerParameteri(nearest_sampler_, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    }
    for (const auto &texture : plan->scratch) {
        const GLenum format = texture.format == FixedFrameFormat::Rgba8 ? GL_RGBA8 : GL_RGBA16F;
        const auto id = Allocate(texture, format);
        if (!id) return false;
        scratch_.push_back({id, format});
    }
    auto texture = [&](std::size_t logical) -> Texture {
        return logical == 0 ? Texture{0, GL_RGBA8} : scratch_[plan->texture_slots[logical]];
    };
    for (const auto &dispatch : plan->dispatches) {
        const auto program = Program(dispatch.glsl);
        if (!program) return false;
        Stage stage{program, {}, OutputSlot(dispatch), texture(dispatch.output), dispatch.size};
        for (std::size_t i = 0; i < dispatch.inputs.size(); ++i) {
            const auto &input = dispatch.inputs[i];
            stage.inputs.push_back({InputSlot(i, stage.output_slot), texture(input.texture), input.sampled});
        }
        stages_.push_back(std::move(stage));
    }
    output_ = texture(plan->output).id;
    return output_ != 0;
}

GLuint AndroidFrameEffects::Apply(GLuint input, aether_frame_output_size source, aether_frame_output_size target) {
    if (!Requested(source, target)) return 0;
    const bool changed = dirty_ || !SameSize(source, source_size_) || !SameSize(target, target_size_);
    if (changed) {
        ClearStages();
        source_size_ = source;
        target_size_ = target;
        dirty_ = false;
        failed_ = !Prepare(source, target);
        if (failed_) {
            ClearStages();
            return 0;
        }
    }
    for (GLuint i = 0; i < sampled_units_; ++i) glBindSampler(i, nearest_sampler_);
    for (const auto &stage : stages_) {
        glUseProgram(stage.program);
        for (const auto &binding : stage.inputs) {
            const auto texture = binding.texture.id ? binding.texture.id : input;
            if (binding.sampled) {
                glActiveTexture(GL_TEXTURE0 + binding.slot);
                glBindTexture(GL_TEXTURE_2D, texture);
            } else {
                glBindImageTexture(binding.slot, texture, 0, GL_FALSE, 0, GL_READ_ONLY, binding.texture.format);
            }
        }
        glBindImageTexture(stage.output_slot, stage.output.id, 0, GL_FALSE, 0, GL_WRITE_ONLY, stage.output.format);
        glDispatchCompute((stage.size.width + 7) / 8, (stage.size.height + 7) / 8, 1);
        glMemoryBarrier(GL_SHADER_IMAGE_ACCESS_BARRIER_BIT | GL_TEXTURE_FETCH_BARRIER_BIT);
        if (glGetError() != GL_NO_ERROR) {
            failed_ = true;
            break;
        }
    }
    for (GLuint i = 0; i < sampled_units_; ++i) glBindSampler(i, 0);
    glActiveTexture(GL_TEXTURE0);
    if (failed_) {
        ClearStages();
        return 0;
    }
    if (changed) {
        __android_log_print(ANDROID_LOG_INFO, "AetherFrameGpu", "GLES frame effects: %zu passes, %ux%u to %ux%u",
                            stages_.size(), source.width, source.height, target.width, target.height);
    }
    return output_;
}
