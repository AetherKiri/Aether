#pragma once

#include <cstdlib>
#include <string_view>

namespace aether::native_host {

inline bool Wa2AudioSilent() {
    const char *value = std::getenv("AETHER_WA2_SILENT");
    return value && std::string_view(value) == "1";
}

} // namespace aether::native_host
