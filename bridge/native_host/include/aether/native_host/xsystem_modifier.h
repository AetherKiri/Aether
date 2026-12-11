#pragma once

#include "engine_api.h"

#include <string>
#include <string_view>

namespace aether::native_host {

// Both playback hosts use this on the native session's owner thread.
class XSystemModifier {
public:
    bool Perform(engine_handle_t engine, std::string_view runtime, bool ready, const char *operation,
                 const char *payload, const char *profile, const char **state_json);
    void Reset(engine_handle_t engine);

private:
    bool requested_ = false;
    bool reporting_ = false;
    std::string state_;
};

} // namespace aether::native_host
