#include "metal_provider_fragment.h"

#include <TargetConditionals.h>

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <limits>
#include <regex>
#include <vector>

#include <glslang/Public/ResourceLimits.h>
#include <glslang/Public/ShaderLang.h>
#include <glslang/SPIRV/GlslangToSpv.h>
#include <spirv_cross/spirv_msl.hpp>

namespace aether::native_host {
namespace {

std::string WrapFragment(std::string source) {
    static const std::regex version(R"(^[ \t]*#[ \t]*version[^\r\n]*(?:\r?\n|$))", std::regex::multiline);
    static const std::regex sampler(R"(\buniform\s+(?:(?:lowp|mediump|highp)\s+)?sampler2D\s+texture([0-7])\s*;)");
    static const std::regex parameters(R"(\buniform\s+(?:(?:lowp|mediump|highp)\s+)?vec4\s+parameters\s*\[\s*8\s*\]\s*;)");
    static const std::regex varying(R"(\bvarying\s+(?:(?:lowp|mediump|highp)\s+)?vec2\s+resultCoord0\s*;)");
    static const std::regex precision(R"(\bprecision\s+(?:lowp|mediump|highp)\s+\w+\s*;)");
    source = std::regex_replace(source, version, "");
    source = std::regex_replace(source, sampler,
                                "layout(set = 0, binding = $1) uniform sampler2D texture$1;");
    source = std::regex_replace(source, parameters, "");
    source = std::regex_replace(source, varying, "");
    source = std::regex_replace(source, precision, "");
    return R"GLSL(#version 450
layout(location = 0) in vec2 resultCoord0;
layout(location = 0) out vec4 aether_color;
layout(std140, set = 0, binding = 8) uniform AetherParameters { vec4 parameters[8]; };
#define texture2D texture
#define gl_FragColor aether_color
)GLSL" + source;
}

std::vector<uint32_t> CompileSpirv(const char *source, EShLanguage stage) {
    static const bool initialized = glslang::InitializeProcess();
    if (!initialized) return {};
    glslang::TShader shader(stage);
    shader.setStrings(&source, 1);
    shader.setEnvInput(glslang::EShSourceGlsl, stage, glslang::EShClientVulkan, 100);
    shader.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_0);
    shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
    constexpr auto rules = static_cast<EShMessages>(EShMsgSpvRules | EShMsgVulkanRules);
    if (!shader.parse(GetDefaultResources(), 450, false, rules)) return {};
    glslang::TProgram program;
    program.addShader(&shader);
    if (!program.link(rules)) return {};
    std::vector<uint32_t> spirv;
    glslang::GlslangToSpv(*program.getIntermediate(stage), spirv);
    return spirv;
}

void ConfigureMetalCompiler(spirv_cross::CompilerMSL &compiler) {
#if TARGET_OS_IOS
    auto options = compiler.get_msl_options();
    options.platform = spirv_cross::CompilerMSL::Options::iOS;
    compiler.set_msl_options(options);
#else
    (void)compiler;
#endif
}

bool SupportedResources(const spirv_cross::ShaderResources &resources) {
    return resources.storage_buffers.empty() && resources.storage_images.empty() &&
        resources.separate_images.empty() && resources.separate_samplers.empty() &&
        resources.push_constant_buffers.empty() && resources.subpass_inputs.empty() &&
        resources.acceleration_structures.empty() && resources.uniform_buffers.size() <= 1;
}

bool BindFragmentTextures(spirv_cross::CompilerMSL &compiler, const spirv_cross::ShaderResources &resources,
                          MetalProviderFragment &fragment, const std::vector<std::string> &names = {}) {
    for (const auto &texture : resources.sampled_images) {
        const auto index = compiler.get_decoration(texture.id, spv::DecorationBinding);
        const auto &type = compiler.get_type(texture.type_id);
        if (compiler.get_decoration(texture.id, spv::DecorationDescriptorSet) != 0 ||
            !type.array.empty() || type.image.dim != spv::Dim2D || type.image.arrayed || type.image.ms) return false;
        if (names.empty() ? index >= 8 || texture.name != "texture" + std::to_string(index)
                          : index >= names.size() || texture.name != names[index]) return false;
        spirv_cross::MSLResourceBinding binding;
        binding.stage = spv::ExecutionModelFragment;
        binding.binding = index;
        binding.msl_texture = index;
        binding.msl_sampler = index;
        compiler.add_msl_resource_binding(binding);
        fragment.texture_mask |= 1u << index;
    }
    return true;
}

bool BindFragmentUniforms(spirv_cross::CompilerMSL &compiler, const spirv_cross::Resource &uniform,
                          const char *name, uint32_t index, MetalProviderFragment &fragment) {
    if (uniform.name != name || compiler.get_decoration(uniform.id, spv::DecorationBinding) != index ||
        compiler.get_decoration(uniform.id, spv::DecorationDescriptorSet) != 0) return false;
    spirv_cross::MSLResourceBinding binding;
    binding.stage = spv::ExecutionModelFragment;
    binding.binding = index;
    binding.msl_buffer = 0;
    compiler.add_msl_resource_binding(binding);
    fragment.uses_parameters = true;
    return true;
}

} // namespace

std::optional<MetalProviderFragment> TranslateMetalProviderFragment(std::string source) {
    auto spirv = CompileSpirv(WrapFragment(std::move(source)).c_str(), EShLangFragment);
    if (spirv.empty()) return std::nullopt;

    try {
        spirv_cross::CompilerMSL compiler(std::move(spirv));
        ConfigureMetalCompiler(compiler);
        const auto active = compiler.get_active_interface_variables();
        const auto resources = compiler.get_shader_resources(active);
        MetalProviderFragment fragment;
        if (!SupportedResources(resources) || !BindFragmentTextures(compiler, resources, fragment)) return std::nullopt;
        if (!resources.uniform_buffers.empty() &&
            !BindFragmentUniforms(compiler, resources.uniform_buffers.front(), "AetherParameters", 8, fragment)) return std::nullopt;
        compiler.set_enabled_interface_variables(active);
        compiler.rename_entry_point("main", "aether_fragment", spv::ExecutionModelFragment);
        fragment.source = compiler.compile();
        return fragment;
    } catch (const spirv_cross::CompilerError &) {
        return std::nullopt;
    }
}

#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
std::optional<std::string> TranslateMetalFrameEffect(const char *source, uint32_t input_count,
                                                     uint32_t output_binding, uint32_t sampled_inputs) {
    if (!source || !input_count || input_count > 16 || output_binding > input_count ||
        sampled_inputs >= (1u << (input_count + 1)) || (sampled_inputs & (1u << output_binding)))
        return std::nullopt;
    auto spirv = CompileSpirv(source, EShLangCompute);
    if (spirv.empty()) return std::nullopt;

    try {
        spirv_cross::CompilerMSL compiler(std::move(spirv));
        ConfigureMetalCompiler(compiler);
        const auto resources = compiler.get_shader_resources();
        if (resources.storage_images.size() + resources.sampled_images.size() != input_count + 1 ||
            !resources.storage_buffers.empty() || !resources.uniform_buffers.empty() ||
            !resources.push_constant_buffers.empty() || !resources.separate_images.empty() ||
            !resources.separate_samplers.empty() || !resources.subpass_inputs.empty()) return std::nullopt;
        uint32_t binding_mask = 0;
        const auto bind = [&](const spirv_cross::Resource &image, bool sampled) {
            const auto index = compiler.get_decoration(image.id, spv::DecorationBinding);
            const auto &type = compiler.get_type(image.type_id);
            if (compiler.get_decoration(image.id, spv::DecorationDescriptorSet) != 0 || index > input_count ||
                ((sampled_inputs & (1u << index)) != 0) != sampled ||
                !type.array.empty() || type.image.dim != spv::Dim2D || type.image.arrayed || type.image.ms)
                return false;
            spirv_cross::MSLResourceBinding binding;
            binding.stage = spv::ExecutionModelGLCompute;
            binding.binding = index;
            binding.msl_texture = index;
            if (sampled) binding.msl_sampler = index;
            compiler.add_msl_resource_binding(binding);
            binding_mask |= 1u << index;
            return true;
        };
        for (const auto &image : resources.storage_images) {
            if (!bind(image, false)) return std::nullopt;
        }
        for (const auto &image : resources.sampled_images) {
            if (!bind(image, true)) return std::nullopt;
        }
        if (binding_mask != (1u << (input_count + 1)) - 1) return std::nullopt;
        compiler.rename_entry_point("main", "aether_frame_effect", spv::ExecutionModelGLCompute);
        return compiler.compile();
    } catch (const spirv_cross::CompilerError &) {
        return std::nullopt;
    }
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
std::optional<MetalArtemisFragment> TranslateMetalArtemisFragment(std::string source) {
    using Kind = MetalArtemisUniform::Kind;
    static const std::regex directives(R"(^[ \t]*#[ \t]*(?:version|extension)\b[^\r\n]*(?:\r?\n|$))",
                                       std::regex::multiline);
    static const std::regex precision(R"(\bprecision\s+(?:lowp|mediump|highp)\s+\w+\s*;)");
    static const std::regex varying(R"(\b(?:varying|attribute)\s+[^;]+;)");
    static const std::regex declaration(R"(\buniform\s+(?:(?:lowp|mediump|highp)\s+)?(sampler2D|float|vec[234]|int|ivec[234]|bool|bvec[234]|mat[234])\s+([A-Za-z_][A-Za-z0-9_]*)\s*(\[\s*[0-9]+\s*\])?\s*;)");
    static const std::regex output(R"(\bgl_FragData\s*\[\s*0\s*\])");
    source = std::regex_replace(source, directives, "");
    source = std::regex_replace(source, precision, "");
    source = std::regex_replace(source, varying, "");
    source = std::regex_replace(source, output, "aether_color");
    MetalArtemisFragment fragment;
    std::vector<Kind> kinds;
    std::string declarations;
    std::string body;
    auto cursor = source.cbegin();
    for (std::sregex_iterator it(source.cbegin(), source.cend(), declaration), end; it != end; ++it) {
        const auto &match = *it;
        body.append(cursor, match[0].first);
        cursor = match[0].second;
        const auto type = match[1].str();
        const auto name = match[2].str();
        if (type == "sampler2D") {
            if (fragment.textures.size() == kMetalArtemisSamplerCount || match[3].matched) return std::nullopt;
            body += "layout(set = 0, binding = " + std::to_string(fragment.textures.size()) +
                ") uniform sampler2D " + name + ";";
            fragment.textures.push_back(name);
        } else {
            declarations += type + " " + name + match[3].str() + ";\n";
            kinds.push_back(type.front() == 'b' ? Kind::Boolean : type.front() == 'i' ? Kind::Integer : Kind::Float);
        }
    }
    body.append(cursor, source.cend());
    std::string wrapped = R"GLSL(#version 450
layout(location = 0) in vec2 resultCoord0;
layout(location = 0) out vec4 aether_color;
#define resultCoord1 resultCoord0
#define texture2D texture
#define gl_FragColor aether_color
)GLSL";
    if (!declarations.empty()) {
        wrapped += "layout(std140, set = 0, binding = " + std::to_string(kMetalArtemisSamplerCount) +
            ") uniform ArtemisParameters {\n" + declarations + "};\n";
    }
    auto spirv = CompileSpirv((wrapped + body).c_str(), EShLangFragment);
    if (spirv.empty()) return std::nullopt;
    try {
        spirv_cross::CompilerMSL compiler(std::move(spirv));
        ConfigureMetalCompiler(compiler);
        const auto active = compiler.get_active_interface_variables();
        const auto resources = compiler.get_shader_resources(active);
        if (!SupportedResources(resources) ||
            !BindFragmentTextures(compiler, resources, fragment.program, fragment.textures)) return std::nullopt;
        if (!resources.uniform_buffers.empty()) {
            const auto &uniform = resources.uniform_buffers.front();
            if (!BindFragmentUniforms(compiler, uniform, "ArtemisParameters", kMetalArtemisSamplerCount,
                                      fragment.program)) return std::nullopt;
            const auto &layout = compiler.get_type(uniform.base_type_id);
            const auto bytes = compiler.get_declared_struct_size(layout);
            if (layout.member_types.size() != kinds.size() || bytes > 64 * 1024) return std::nullopt;
            fragment.uniform_size = (bytes + 15) & ~size_t{15};
            for (uint32_t i = 0; i < layout.member_types.size(); ++i) {
                const auto &type = compiler.get_type(layout.member_types[i]);
                fragment.uniforms.push_back({compiler.get_member_name(layout.self, i), kinds[i],
                    compiler.type_struct_member_offset(layout, i), type.vecsize, type.columns,
                    type.array.empty() ? 1u : type.array.front(),
                    type.array.empty() ? 0u : compiler.type_struct_member_array_stride(layout, i),
                    type.columns == 1 ? 0u : compiler.type_struct_member_matrix_stride(layout, i)});
            }
        }
        compiler.set_enabled_interface_variables(active);
        compiler.rename_entry_point("main", "aether_fragment", spv::ExecutionModelFragment);
        fragment.program.source = compiler.compile();
        return fragment;
    } catch (const spirv_cross::CompilerError &) {
        return std::nullopt;
    }
}

std::vector<uint8_t> PackMetalArtemisUniforms(const MetalArtemisFragment &fragment,
                                              const engine_runtime_fragment_shader_request_v1_t &request) {
    using Kind = MetalArtemisUniform::Kind;
    std::vector<uint8_t> data(fragment.uniform_size);
    const std::array<float, 3> color{static_cast<float>((request.color_multiply >> 16) & 255u) / 255.0f,
        static_cast<float>((request.color_multiply >> 8) & 255u) / 255.0f,
        static_cast<float>(request.color_multiply & 255u) / 255.0f};
    for (const auto &uniform : fragment.uniforms) {
        const float *values = nullptr;
        uint32_t count = 0;
        if (uniform.name == "alpha") {
            values = &request.alpha;
            count = 1;
        } else if (uniform.name == "colorMultiply") {
            values = color.data();
            count = color.size();
        } else if (uniform.name != "maskTransitionVague" && uniform.name != "maskTransitionStep") {
            for (uint32_t i = 0; i < request.constant_count; ++i) {
                if (uniform.name == request.constants[i].name_utf8) {
                    values = request.constants[i].values;
                    count = request.constants[i].value_count;
                    break;
                }
            }
        }
        if (!values) continue;
        for (uint32_t element = 0; element < uniform.elements; ++element) {
            for (uint32_t column = 0; column < uniform.columns; ++column) {
                for (uint32_t row = 0; row < uniform.rows; ++row) {
                    const auto index = (element * uniform.columns + column) * uniform.rows + row;
                    if (index >= count || !std::isfinite(values[index])) continue;
                    auto *output = data.data() + uniform.offset + element * uniform.array_stride +
                        column * uniform.matrix_stride + row * sizeof(float);
                    if (uniform.kind == Kind::Float) {
                        std::memcpy(output, values + index, sizeof(float));
                    } else {
                        const auto converted = uniform.kind == Kind::Boolean ? int32_t(values[index] != 0.0f) :
                            static_cast<int32_t>(std::clamp<double>(values[index], std::numeric_limits<int32_t>::min(),
                                                         std::numeric_limits<int32_t>::max()));
                        std::memcpy(output, &converted, sizeof(converted));
                    }
                }
            }
        }
    }
    return data;
}
#endif

} // namespace aether::native_host
