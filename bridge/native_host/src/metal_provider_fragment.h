#pragma once

#include <cstdint>
#include <optional>
#include <string>

namespace aether::native_host {

struct MetalProviderFragment {
    std::string source;
    uint32_t texture_mask = 0;
    bool uses_parameters = false;
};

std::optional<MetalProviderFragment> TranslateMetalProviderFragment(std::string source);

} // namespace aether::native_host
