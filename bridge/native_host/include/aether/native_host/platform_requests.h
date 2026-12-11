#pragma once

#include "engine_api.h"

#include <array>
#include <string>
#include <vector>

namespace aether::native_host {

struct PlatformRequest {
    std::string operation;
    std::string argument;
};

// Keep a queued request intact when it exceeds the common buffer size.
// Hosts call this on the session's serialized execution context.
inline bool PollPlatformRequest(engine_handle_t engine, PlatformRequest &request) {
    std::array<char, 64> operation;
    std::array<char, 8192> argument;
    uint32_t available = 0;
    auto result = engine_poll_platform_request(engine, operation.data(), operation.size(),
                                               argument.data(), argument.size(), &available);
    if (result == ENGINE_RESULT_INVALID_ARGUMENT && available > 1) {
        const auto capacity = available;
        std::vector<char> long_operation(capacity), long_argument(capacity);
        result = engine_poll_platform_request(engine, long_operation.data(), capacity,
                                               long_argument.data(), capacity, &available);
        if (result != ENGINE_RESULT_OK || available == 0) return false;
        request.operation = long_operation.data();
        request.argument = long_argument.data();
        return true;
    }
    if (result != ENGINE_RESULT_OK || available == 0) return false;
    request.operation = operation.data();
    request.argument = argument.data();
    return true;
}

} // namespace aether::native_host
