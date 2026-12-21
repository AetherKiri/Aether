#pragma once
#include "engine_runtime_provider.h"
#if defined(_WIN32)
#define AETHER_XSYSTEM35_API __declspec(dllexport)
#elif defined(__GNUC__) || defined(__clang__)
#define AETHER_XSYSTEM35_API __attribute__((visibility("default")))
#else
#define AETHER_XSYSTEM35_API
#endif
#ifdef __cplusplus
extern "C" {
#endif
AETHER_XSYSTEM35_API const engine_runtime_provider_v1_t *
aetherkiri_xsystem35_get_runtime_provider(void);
#ifdef __cplusplus
}
#endif
