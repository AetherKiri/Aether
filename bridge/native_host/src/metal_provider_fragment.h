#pragma once

#include "engine_runtime_provider.h"

#include <cstddef>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <vector>

namespace aether::native_host {

struct MetalProviderFragment {
    std::string source;
    uint32_t texture_mask = 0;
    bool uses_parameters = false;
};

std::optional<MetalProviderFragment> TranslateMetalProviderFragment(std::string source);

#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
std::optional<std::string> TranslateMetalFrameEffect(const char *source, uint32_t input_count,
                                                     uint32_t output_binding, uint32_t sampled_inputs);
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
inline constexpr uint32_t kMetalArtemisSamplerCount = 16;

struct MetalArtemisUniform {
    enum class Kind { Float, Integer, Boolean };
    std::string name;
    Kind kind;
    uint32_t offset;
    uint32_t rows;
    uint32_t columns;
    uint32_t elements;
    uint32_t array_stride;
    uint32_t matrix_stride;
};

struct MetalArtemisFragment {
    MetalProviderFragment program;
    std::vector<std::string> textures;
    std::vector<MetalArtemisUniform> uniforms;
    size_t uniform_size = 0;
};

std::optional<MetalArtemisFragment> TranslateMetalArtemisFragment(std::string source);
std::vector<uint8_t> PackMetalArtemisUniforms(const MetalArtemisFragment &fragment,
                                              const engine_runtime_fragment_shader_request_v1_t &request);
class ArtemisMetalFragments;
std::shared_ptr<ArtemisMetalFragments> NewArtemisMetalFragments();
engine_runtime_fragment_shader_host_v1_t ArtemisMetalFragmentHost(ArtemisMetalFragments &fragments);
#endif

} // namespace aether::native_host
