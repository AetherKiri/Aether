#include "metal_provider_fragment.h"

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

std::vector<uint32_t> CompileSpirv(const std::string &source) {
    static const bool initialized = glslang::InitializeProcess();
    if (!initialized) return {};
    glslang::TShader shader(EShLangFragment);
    auto *code = source.c_str();
    shader.setStrings(&code, 1);
    shader.setEnvInput(glslang::EShSourceGlsl, EShLangFragment, glslang::EShClientVulkan, 100);
    shader.setEnvClient(glslang::EShClientVulkan, glslang::EShTargetVulkan_1_0);
    shader.setEnvTarget(glslang::EShTargetSpv, glslang::EShTargetSpv_1_0);
    constexpr auto rules = static_cast<EShMessages>(EShMsgSpvRules | EShMsgVulkanRules);
    if (!shader.parse(GetDefaultResources(), 450, false, rules)) return {};
    glslang::TProgram program;
    program.addShader(&shader);
    if (!program.link(rules)) return {};
    std::vector<uint32_t> spirv;
    glslang::GlslangToSpv(*program.getIntermediate(EShLangFragment), spirv);
    return spirv;
}

} // namespace

std::optional<MetalProviderFragment> TranslateMetalProviderFragment(std::string source) {
    auto spirv = CompileSpirv(WrapFragment(std::move(source)));
    if (spirv.empty()) return std::nullopt;

    try {
        spirv_cross::CompilerMSL compiler(std::move(spirv));
        const auto active = compiler.get_active_interface_variables();
        const auto resources = compiler.get_shader_resources(active);
        if (!resources.storage_buffers.empty() || !resources.storage_images.empty() ||
            !resources.separate_images.empty() || !resources.separate_samplers.empty() ||
            !resources.push_constant_buffers.empty() || !resources.subpass_inputs.empty() ||
            !resources.acceleration_structures.empty() || resources.uniform_buffers.size() > 1) {
            return std::nullopt;
        }
        MetalProviderFragment fragment;
        for (const auto &texture : resources.sampled_images) {
            const auto index = compiler.get_decoration(texture.id, spv::DecorationBinding);
            const auto &type = compiler.get_type(texture.type_id);
            if (index >= 8 || compiler.get_decoration(texture.id, spv::DecorationDescriptorSet) != 0 ||
                texture.name != "texture" + std::to_string(index) || !type.array.empty() ||
                type.image.dim != spv::Dim2D || type.image.arrayed || type.image.ms) return std::nullopt;
            spirv_cross::MSLResourceBinding binding;
            binding.stage = spv::ExecutionModelFragment;
            binding.binding = index;
            binding.msl_texture = index;
            binding.msl_sampler = index;
            compiler.add_msl_resource_binding(binding);
            fragment.texture_mask |= 1u << index;
        }
        if (!resources.uniform_buffers.empty()) {
            const auto &uniform = resources.uniform_buffers.front();
            if (uniform.name != "AetherParameters" ||
                compiler.get_decoration(uniform.id, spv::DecorationBinding) != 8 ||
                compiler.get_decoration(uniform.id, spv::DecorationDescriptorSet) != 0) return std::nullopt;
            spirv_cross::MSLResourceBinding binding;
            binding.stage = spv::ExecutionModelFragment;
            binding.binding = 8;
            binding.msl_buffer = 0;
            compiler.add_msl_resource_binding(binding);
            fragment.uses_parameters = true;
        }
        compiler.set_enabled_interface_variables(active);
        compiler.rename_entry_point("main", "aether_fragment", spv::ExecutionModelFragment);
        fragment.source = compiler.compile();
        return fragment;
    } catch (const spirv_cross::CompilerError &) {
        return std::nullopt;
    }
}

} // namespace aether::native_host
