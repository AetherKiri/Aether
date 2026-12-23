#pragma once
#include "engine_runtime_provider.h"
#if defined(_WIN32)
#define AETHER_SYSTEM3_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define AETHER_SYSTEM3_API __attribute__((visibility("default")))
#else
#define AETHER_SYSTEM3_API
#endif
#ifdef __cplusplus
extern "C" {
#endif
AETHER_SYSTEM3_API const engine_runtime_provider_v1_t *
aetherkiri_system3_get_runtime_provider(void);
#ifdef __cplusplus
}
#endif
