#include "aether/native_host/runtime_tick_pacer.h"

#include <iostream>
#include <stdexcept>

using aether::native_host::ArtemisRuntimeTicks;

namespace {
void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void CheckCadence(int callbacks, double host_delta, int expected_ticks, uint32_t expected_milliseconds) {
    ArtemisRuntimeTicks ticks;
    int completed = 0;
    uint32_t milliseconds = 0;
    for (int i = 0; i < callbacks; ++i) {
        if (const auto tick = ticks.Advance(host_delta)) {
            ++completed;
            milliseconds += *tick;
        }
    }
    Require(completed == expected_ticks, "Unexpected Artemis logical frame count");
    Require(milliseconds == expected_milliseconds, "Artemis elapsed milliseconds drifted");
}
}

int main() {
    try {
        // Flutter mobile timers schedule a 16 ms callback. That cadence is
        // faster than the authored 60 Hz runtime clock.
        CheckCadence(60, 0.016, 57, 960);
        CheckCadence(60, 1.0 / 60.0, 60, 1000);
        CheckCadence(120, 1.0 / 120.0, 60, 1000);

        ArtemisRuntimeTicks ticks;
        Require(ticks.Advance(0.1505) == 151u, "A slow callback must carry its elapsed time in one update");
        Require(ticks.Advance(0.0166) == 16u, "Milliseconds lost their fractional remainder");
        Require(!ticks.Advance(0.010), "Sub-frame callback advanced the VM");
        ticks.Reset();
        Require(!ticks.Advance(0.010), "Paused session leaked its old clock phase");
        Require(ticks.Advance(0.007) == 17u, "Resumed session lost time");
        std::cout << "ARTEMIS_NATIVE_TIMING_OK\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
