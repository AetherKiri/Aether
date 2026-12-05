#pragma once

#include <cstdint>

namespace aetherkiri::visualarts {

enum class Engine : uint32_t { Unknown, Avg32, RealLive, Uk2, Siglus };
Engine Probe(const char *root);
void RegisterRuntimeProviders();

}
