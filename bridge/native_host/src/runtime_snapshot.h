#pragma once

#include "engine_api.h"

#include <nlohmann/json.hpp>
#include <vector>

namespace aether::native_host {

// Provider v1 can truncate a snapshot to fit the output buffer.
inline nlohmann::json ReadPluginSnapshot(engine_handle_t engine, std::vector<char> &buffer) {
    uint32_t written = 0;
    for (;;) {
        const auto size = static_cast<uint32_t>(buffer.size());
        if (engine_get_plugin_debug_info(engine, buffer.data(), size, &written) != ENGINE_RESULT_OK) return {};
        if (written < size - 1)
            return nlohmann::json::parse(buffer.data(), buffer.data() + written, nullptr, false);
        if (size >= 1024 * 1024) return {};
        buffer.resize(size * 2);
    }
}

} // namespace aether::native_host
