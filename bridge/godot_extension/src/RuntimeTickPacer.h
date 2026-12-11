#ifndef AETHERKIRI_GODOT_EXTENSION_RUNTIME_TICK_PACER_H_
#define AETHERKIRI_GODOT_EXTENSION_RUNTIME_TICK_PACER_H_

#include "../../native_host/include/aether/native_host/runtime_tick_pacer.h"

namespace aetherkiri::godot_host {
using aether::native_host::ArtemisLogicalFramePacer;
using aether::native_host::RuntimeTickMillisecondQuantizer;
}  // namespace aetherkiri::godot_host

#endif  // AETHERKIRI_GODOT_EXTENSION_RUNTIME_TICK_PACER_H_
