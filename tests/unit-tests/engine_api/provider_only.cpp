#include <catch2/catch_test_macros.hpp>
#include "engine_api.h"
#include "engine_runtime_provider.h"
#include <chrono>
#include <filesystem>
#include <string>

namespace {
struct State {
  uint32_t width = 0, height = 0;
  std::string calls;
} state;

const engine_runtime_provider_v1_t provider = [] {
  engine_runtime_provider_v1_t api{};
  api.struct_size = sizeof(api);
  api.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
  api.runtime_id_utf8 = "provider-only-surface-test";
  api.display_name_utf8 = "Provider-only presentation contract";
  api.probe = [](void*, const char*) -> int32_t { return 100; };
  api.create = [](void*, const engine_runtime_host_v1_t*,
                  const engine_create_desc_t*, void** output) {
    state.calls += 'C';
    *output = &state;
    return ENGINE_RESULT_OK;
  };
  api.destroy = [](void*) { state.calls += 'D'; };
  api.set_surface_size = [](void*, uint32_t width, uint32_t height) {
    state.calls += 'S';
    state.width = width;
    state.height = height;
    return ENGINE_RESULT_OK;
  };
  api.open_game = [](void*, const char*, const char*) {
    state.calls += 'O';
    return state.width == 640 && state.height == 360
               ? ENGINE_RESULT_OK : ENGINE_RESULT_INTERNAL_ERROR;
  };
  api.tick = [](void*, uint32_t) { return ENGINE_RESULT_OK; };
  return api;
}();

struct LicensedSurfaceState {
  const engine_runtime_licensed_content_host_v1_t* host = nullptr;
};

const engine_runtime_provider_v1_t licensed_provider = [] {
  engine_runtime_provider_v1_t api{};
  api.struct_size = sizeof(api);
  api.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
  api.runtime_id_utf8 = "licensed-content-surface-test";
  api.display_name_utf8 = "Licensed content surface test";
  api.probe = [](void*, const char*) -> int32_t { return 100; };
  api.create = [](void*, const engine_runtime_host_v1_t* host,
                  const engine_create_desc_t* desc, void** output) {
    auto* surface = static_cast<LicensedSurfaceState*>(desc->user_data);
    if (surface == nullptr) return ENGINE_RESULT_INVALID_ARGUMENT;
    surface->host =
        static_cast<const engine_runtime_licensed_content_host_v1_t*>(
            host != nullptr ? host->reserved_ptr[2] : nullptr);
    *output = surface;
    return ENGINE_RESULT_OK;
  };
  api.destroy = [](void*) {};
  api.open_game = [](void*, const char*, const char*) {
    return ENGINE_RESULT_OK;
  };
  api.tick = [](void*, uint32_t) { return ENGINE_RESULT_OK; };
  return api;
}();

engine_result_t licensedTransform(
    void*, engine_runtime_licensed_content_kind_t, const char*, const uint8_t*,
    size_t, uint8_t**, size_t*, char*, uint32_t) {
  return ENGINE_RESULT_NOT_SUPPORTED;
}

engine_result_t licensedRelease(void*, uint8_t*, size_t) {
  return ENGINE_RESULT_OK;
}

struct Fixture {
  engine_handle_t handle = nullptr;
  std::filesystem::path path = std::filesystem::temp_directory_path() /
      ("aether-provider-only-" + std::to_string(
          std::chrono::steady_clock::now().time_since_epoch().count()));
  ~Fixture() {
    if (handle) engine_destroy(handle);
    std::error_code error;
    std::filesystem::remove_all(path, error);
  }
};

struct LicensedFixture {
  LicensedSurfaceState surface;
  Fixture fixture;
  void create() {
    std::filesystem::create_directories(fixture.path);
    const auto root = fixture.path.u8string();
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    desc.writable_path_utf8 = root.c_str();
    desc.cache_path_utf8 = root.c_str();
    desc.user_data = &surface;
    REQUIRE(engine_create(&desc, &fixture.handle) == ENGINE_RESULT_OK);
  }
  void open() {
    engine_option_t runtime{};
    runtime.key_utf8 = "runtime";
    runtime.value_utf8 = licensed_provider.runtime_id_utf8;
    REQUIRE(engine_set_option(fixture.handle, &runtime) == ENGINE_RESULT_OK);
    REQUIRE(engine_open_game(fixture.handle, fixture.path.u8string().c_str(),
                             nullptr) == ENGINE_RESULT_OK);
  }
};

struct ResetLicensedHost {
  ~ResetLicensedHost() { engine_install_licensed_content_host(nullptr); }
};
}  // namespace

TEST_CASE("Provider-only hosts replay pre-open surface dimensions") {
  Fixture fixture;
  std::filesystem::create_directories(fixture.path);
  const std::string root = fixture.path.u8string();
  REQUIRE(engine_register_runtime_provider(&provider) == ENGINE_RESULT_OK);
  engine_create_desc_t desc{};
  desc.struct_size = sizeof(desc);
  desc.api_version = ENGINE_API_VERSION;
  desc.writable_path_utf8 = root.c_str();
  desc.cache_path_utf8 = root.c_str();
  REQUIRE(engine_create(&desc, &fixture.handle) == ENGINE_RESULT_OK);
  REQUIRE(engine_set_surface_size(fixture.handle, 320, 180) == ENGINE_RESULT_OK);
  REQUIRE(engine_set_surface_size(fixture.handle, 640, 360) == ENGINE_RESULT_OK);
  REQUIRE(state.calls.empty());
  REQUIRE(engine_set_surface_size(fixture.handle, 0, 999) == ENGINE_RESULT_INVALID_ARGUMENT);
  REQUIRE(engine_set_surface_size(fixture.handle, 999, 0) == ENGINE_RESULT_INVALID_ARGUMENT);
  engine_option_t runtime{};
  runtime.key_utf8 = "runtime";
  runtime.value_utf8 = provider.runtime_id_utf8;
  REQUIRE(engine_set_option(fixture.handle, &runtime) == ENGINE_RESULT_OK);
  REQUIRE(engine_open_game(fixture.handle, root.c_str(), nullptr) == ENGINE_RESULT_OK);
  REQUIRE(state.calls == "CSO");
  REQUIRE(state.width == 640);
  REQUIRE(state.height == 360);
  REQUIRE(engine_set_surface_size(fixture.handle, 800, 450) == ENGINE_RESULT_OK);
  REQUIRE(state.calls == "CSOS");
  REQUIRE(state.width == 800);
  REQUIRE(state.height == 450);
}

TEST_CASE("Licensed content handlers reach newly created providers") {
  LicensedFixture fixture;
  ResetLicensedHost reset;
  REQUIRE(engine_register_runtime_provider(&licensed_provider) ==
          ENGINE_RESULT_OK);
  engine_runtime_licensed_content_host_v1_t licensed{};
  licensed.struct_size = sizeof(licensed);
  licensed.api_version = ENGINE_RUNTIME_LICENSED_CONTENT_HOST_API_VERSION;
  licensed.user_data = &fixture.surface;
  licensed.transform = &licensedTransform;
  licensed.release = &licensedRelease;
  engine_runtime_licensed_content_host_v1_t invalid{};
  REQUIRE(engine_install_licensed_content_host(&invalid) ==
          ENGINE_RESULT_INVALID_ARGUMENT);
  invalid.struct_size = sizeof(invalid);
  invalid.api_version = ENGINE_RUNTIME_LICENSED_CONTENT_HOST_API_VERSION;
  REQUIRE(engine_install_licensed_content_host(&invalid) ==
          ENGINE_RESULT_INVALID_ARGUMENT);
  REQUIRE(engine_install_licensed_content_host(&licensed) == ENGINE_RESULT_OK);

  fixture.create();
  fixture.open();
  REQUIRE(fixture.surface.host != nullptr);
  REQUIRE(fixture.surface.host->user_data == &fixture.surface);
  REQUIRE(fixture.surface.host->transform == &licensedTransform);
  REQUIRE(engine_install_licensed_content_host(nullptr) == ENGINE_RESULT_OK);
}

TEST_CASE("Licensed content tables are copied on install and pinned at engine creation") {
  REQUIRE(engine_register_runtime_provider(&licensed_provider) ==
          ENGINE_RESULT_OK);
  int first_context = 1, second_context = 2;
  ResetLicensedHost reset;
  LicensedFixture first, second, removed;
  struct ExtendedHost {
    engine_runtime_licensed_content_host_v1_t v1;
    uint64_t extra;
  } extended{};
  auto& table = extended.v1;
  table.struct_size = sizeof(extended);
  table.api_version = ENGINE_RUNTIME_LICENSED_CONTENT_HOST_API_VERSION;
  table.user_data = &first_context;
  table.transform = &licensedTransform;
  table.release = &licensedRelease;
  REQUIRE(engine_install_licensed_content_host(&table) == ENGINE_RESULT_OK);

  // The caller may reuse the input table as soon as installation returns.
  table.user_data = &second_context;
  first.create();
  REQUIRE(engine_install_licensed_content_host(&table) == ENGINE_RESULT_OK);
  table.release = nullptr;
  REQUIRE(engine_install_licensed_content_host(&table) ==
          ENGINE_RESULT_INVALID_ARGUMENT);
  second.create();
  REQUIRE(engine_install_licensed_content_host(nullptr) == ENGINE_RESULT_OK);
  removed.create();

  // Runtime selection can be delayed until long after the handle was created.
  first.open();
  second.open();
  removed.open();
  REQUIRE(first.surface.host != nullptr);
  REQUIRE(first.surface.host->struct_size == sizeof(table));
  REQUIRE(first.surface.host->user_data == &first_context);
  REQUIRE(second.surface.host != nullptr);
  REQUIRE(second.surface.host->user_data == &second_context);
  REQUIRE(second.surface.host->release == &licensedRelease);
  REQUIRE(removed.surface.host == nullptr);
}
