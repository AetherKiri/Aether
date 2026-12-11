#pragma once
#include "engine_runtime_provider.h"
#include <stdexcept>
#include <string>

namespace aether::tests {
    inline void CheckAliceSoftModifierInput(const engine_runtime_provider_v1_t &provider, void *runtime) {
        for (int key : {0x10, 0x11, 0x12, 0xa0, 0xa1, 0xa2, 0xa3, 0xa4, 0xa5}) {
            engine_input_event_t event{};
            event.struct_size = sizeof(event);
            event.key_code = key;
            for (const auto type : {ENGINE_INPUT_EVENT_KEY_DOWN, ENGINE_INPUT_EVENT_KEY_UP}) {
                event.type = type;
                if (provider.send_input(runtime, &event) != ENGINE_RESULT_OK) {
                    throw std::runtime_error("Unsupported modifier key " + std::to_string(key) +
                                             " for event " + std::to_string(type));
                }
            }
        }
    }
}
