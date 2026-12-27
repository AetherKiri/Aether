#pragma once
#include "engine_runtime_provider.h"

#if defined(_WIN32)
#if defined(AETHER_MAJIRO_EXPORTS)
#define AETHER_MAJIRO_API __declspec(dllexport)
#else
#define AETHER_MAJIRO_API __declspec(dllimport)
#endif
#else
#define AETHER_MAJIRO_API __attribute__((visibility("default")))
#endif

extern "C" AETHER_MAJIRO_API const engine_runtime_provider_v1_t *
AetherMajiroProvider();

#if defined(__ANDROID__)
extern "C" AETHER_MAJIRO_API bool AetherMajiroInitializeAndroid(void *vm, void *application);
#endif
