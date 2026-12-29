#include "engine_runtime_provider.h"

#include <catch2/catch_test_macros.hpp>
#include <memory>
#include <string_view>

#ifdef EXPECT_GPU_BRIDGE
#include "engine_gpu_bridge.h"

// A host may expose the bridge before a renderer attaches its callbacks.
const TVPGodotGpuBridgeCallbacks* TVPGodotGpuBridgeGet() { return nullptr; }
#endif

extern "C" void AetherRegisterArtemisRuntime();

namespace {
const engine_runtime_provider_v1_t* provider = nullptr;
int registrations = 0;
}

extern "C" engine_result_t engine_register_runtime_provider(
    const engine_runtime_provider_v1_t* registered) {
  provider = registered;
  ++registrations;
  return ENGINE_RESULT_OK;
}

TEST_CASE("Artemis registers the frame callbacks offered by the host") {
  AetherRegisterArtemisRuntime();
  AetherRegisterArtemisRuntime();
  REQUIRE(registrations == 1);
  REQUIRE(provider != nullptr);
  REQUIRE(provider->struct_size == sizeof(*provider));
  REQUIRE(provider->api_version == ENGINE_RUNTIME_PROVIDER_API_VERSION);
  CHECK(std::string_view(provider->runtime_id_utf8) == "artemis");
  CHECK(provider->read_frame_rgba != nullptr);

  engine_runtime_host_v1_t host{};
  host.struct_size = sizeof(host);
  host.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
  engine_create_desc_t desc{};
  desc.struct_size = sizeof(desc);
  desc.api_version = ENGINE_API_VERSION;
  void* instance = nullptr;
  REQUIRE(provider->create(provider->provider_user_data, &host, &desc, &instance) ==
          ENGINE_RESULT_OK);
  std::unique_ptr<void, decltype(provider->destroy)> runtime(instance, provider->destroy);
  REQUIRE(runtime != nullptr);
  uint32_t flags = UINT32_MAX;
  REQUIRE(provider->get_godot_presentation_state != nullptr);
  REQUIRE(provider->get_godot_presentation_state(runtime.get(), &flags) == ENGINE_RESULT_OK);
  CHECK(flags == ENGINE_GODOT_PRESENTATION_STATE_NONE);

  const auto texture = provider->get_godot_native_frame_texture;
#ifdef EXPECT_GPU_BRIDGE
  REQUIRE(texture != nullptr);
  uint64_t id = 0, serial = 0;
  uint32_t width = 0, height = 0;
  CHECK(texture(runtime.get(), &id, &width, &height, &serial) ==
        ENGINE_RESULT_NOT_SUPPORTED);
#else
  CHECK(texture == nullptr);
#endif
}
