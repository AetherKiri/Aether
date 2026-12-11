#include "advhd_standalone.h"

#if defined(__ANDROID__)
#include "gles_model_gpu.h"

#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <unordered_map>
#else
#include "aether/native_host/metal_provider_gpu.h"
#endif
#include "advhd/lua_vm.h"
#include "advhd/model_driver.h"
#include "advhd/provider.h"
#include "advhd/resources.h"
#if !defined(AETHER_NATIVE_HOST_ADVHD_MOTIONPLAYER)
#include "emote/EmoteSdkBridge.h"
#endif
#include "provider_movie_host.h"

namespace aether::native_host {
namespace {

#if defined(__ANDROID__)
using Provider = engine_runtime_provider_v1_t;

std::mutex gpu_mutex;
std::unordered_map<void *, std::unique_ptr<GlesModelGpu>> gpu_sessions;

GlesModelGpu *GpuFor(void *runtime) {
    const std::lock_guard lock(gpu_mutex);
    const auto found = gpu_sessions.find(runtime);
    return found == gpu_sessions.end() ? nullptr : found->second.get();
}

engine_result_t Create(void *data, const engine_runtime_host_v1_t *host,
                       const engine_create_desc_t *description, void **result) {
    if (!host || host->struct_size < sizeof(*host) || !result) return ENGINE_RESULT_INVALID_ARGUMENT;
    *result = nullptr;
    try {
        auto gpu = GlesModelGpu::Create(GlesModelGpu::Profile::Advhd);
        GlesModelGpu::Scope scope(gpu.get());
        if (!scope) return ENGINE_RESULT_NOT_SUPPORTED;
        // These trampolines dispatch through the current thread's EGL scope.
        static std::once_flag gpu_registered;
        std::call_once(gpu_registered, [] {
            aetherkiri::advhd::RegisterGpuBridge(GlesModelGpu::Callbacks(), GlesModelGpu::BatchCallbacks(),
                                                GlesModelGpu::FragmentCallbacks());
        });
        auto services = *host;
        services.reserved_ptr[1] = StandaloneProviderMovieHost();
        const auto &provider = aetherkiri::advhd::Provider();
        const auto created = provider.create(data, &services, description, result);
        if (created != ENGINE_RESULT_OK) return created;
        if (!*result) return ENGINE_RESULT_INTERNAL_ERROR;
        try {
            const std::lock_guard lock(gpu_mutex);
            if (gpu_sessions.try_emplace(*result, std::move(gpu)).second) return ENGINE_RESULT_OK;
        } catch (const std::bad_alloc &) {
            provider.destroy(*result);
        }
        *result = nullptr;
        return ENGINE_RESULT_INTERNAL_ERROR;
    } catch (const std::bad_alloc &) {
        return ENGINE_RESULT_INTERNAL_ERROR;
    }
}

void Destroy(void *runtime) {
    std::unique_ptr<GlesModelGpu> gpu;
    {
        const std::lock_guard lock(gpu_mutex);
        const auto found = gpu_sessions.find(runtime);
        if (found != gpu_sessions.end()) {
            gpu = std::move(found->second);
            gpu_sessions.erase(found);
        }
    }
    // The engine joins asynchronous startup before destroying the provider.
    GlesModelGpu::Scope scope(gpu.get());
    aetherkiri::advhd::Provider().destroy(runtime);
}

engine_result_t Open(void *runtime, const char *root, const char *startup) {
    GlesModelGpu::Scope scope(GpuFor(runtime), GlesModelGpu::Scope::Access::Startup);
    return scope ? aetherkiri::advhd::Provider().open_game(runtime, root, startup) : ENGINE_RESULT_INTERNAL_ERROR;
}

template <auto Callback, typename... Args>
engine_result_t WithGpu(void *runtime, Args... args) {
    GlesModelGpu::Scope scope(GpuFor(runtime));
    return scope ? (aetherkiri::advhd::Provider().*Callback)(runtime, args...) : ENGINE_RESULT_INTERNAL_ERROR;
}

engine_result_t RendererInfo(void *runtime, char *out, uint32_t size) {
    constexpr char info[] = "runtime=advhd renderer=gles";
    if (!runtime || !out || size < sizeof(info)) return ENGINE_RESULT_INVALID_ARGUMENT;
    std::memcpy(out, info, sizeof(info));
    return ENGINE_RESULT_OK;
}
#else
engine_result_t Create(void *data, const engine_runtime_host_v1_t *host,
                       const engine_create_desc_t *description, void **result) {
    if (!host || host->struct_size < sizeof(*host) || !result) return ENGINE_RESULT_INVALID_ARGUMENT;
    *result = nullptr;
    MetalProviderGpuCallbacks gpu;
    if (!BeginMetalProviderGpu(gpu)) return ENGINE_RESULT_NOT_SUPPORTED;
    if (!gpu.fragments) {
        EndMetalProviderGpu();
        return ENGINE_RESULT_NOT_SUPPORTED;
    }
    aetherkiri::advhd::RegisterGpuBridge(gpu.textures, gpu.batches, gpu.fragments);
    auto services = *host;
    services.reserved_ptr[1] = StandaloneProviderMovieHost();
    const auto created = aetherkiri::advhd::Provider().create(data, &services, description, result);
    if (created != ENGINE_RESULT_OK) {
        aetherkiri::advhd::RegisterGpuBridge(nullptr, nullptr, nullptr);
        EndMetalProviderGpu();
    }
    return created;
}

void Destroy(void *runtime) {
    aetherkiri::advhd::Provider().destroy(runtime);
    aetherkiri::advhd::RegisterGpuBridge(nullptr, nullptr, nullptr);
    EndMetalProviderGpu();
}
#endif

} // namespace

void RegisterStandaloneAdvhdRuntime() {
    static const auto provider = [] {
        auto descriptor = aetherkiri::advhd::Provider();
        descriptor.create = Create;
        descriptor.destroy = Destroy;
#if defined(__ANDROID__)
        descriptor.open_game = Open;
        descriptor.tick = &WithGpu<&Provider::tick>;
        descriptor.pause = &WithGpu<&Provider::pause>;
        descriptor.resume = &WithGpu<&Provider::resume>;
        descriptor.set_option = &WithGpu<&Provider::set_option>;
        descriptor.send_input = &WithGpu<&Provider::send_input>;
        descriptor.read_frame_rgba = &WithGpu<&Provider::read_frame_rgba>;
        descriptor.submit_platform_response = &WithGpu<&Provider::submit_platform_response>;
        descriptor.get_godot_native_frame_texture = nullptr;
        descriptor.get_renderer_info = RendererInfo;
#endif
        return descriptor;
    }();
    aetherkiri::advhd::RegisterModelFactory([](const auto &options, std::string *error) {
#if defined(AETHER_NATIVE_HOST_ADVHD_MOTIONPLAYER)
        return aetherkiri::advhd::CreateMotionModel(options, error);
#else
        return aetherkiri::advhd::WrapModelPlayer(
            aetherinternal::artemis::runtime::CreateSdkArtemisEmotePlayerBridge(options, error));
#endif
    });
    engine_register_runtime_provider(&provider);
}

#if defined(AETHER_NATIVE_HOST_WITH_IOS_MANAGED_SAVES) || defined(__ANDROID__)
std::string AdvhdGameId(const std::filesystem::path &game_root) {
    namespace advhd = aetherkiri::advhd;
    try {
        const advhd::Resources resources(game_root);
        const char *archive = "Script.arc";
        auto game = std::vector<uint8_t>{};
        try {
            game = resources.read("GameInfo.lua", archive);
        } catch (const advhd::ResourceNotFound &) {
            archive = "Script2.arc";
            game = resources.read("GameInfo.lua", archive);
        }
        const auto variables = resources.read("VariableSize.lua", archive);
        const auto &abi = !game.empty() && game.front() == 0x1b ? game : variables;
        const bool modern = abi.size() > 13 && abi[0] == 0x1b && abi[4] == 0x53;
        advhd::LuaVm lua;
        if (modern) lua.reset(advhd::LuaVersion::Modern53);
        lua.load(game, "GameInfo.lua");
        lua.load(variables, "VariableSize.lua");
        lua.load(resources.read("VersionInfo.lua", archive), "VersionInfo.lua");
        const auto info = lua.call("getAppInfo");
        if (info.size() < 6) return {};
        const auto *id = std::get_if<std::string>(&info[3]);
        return id ? advhd::DecodeText(*id, modern) : std::string{};
    } catch (const std::exception &) {
        // An unidentified game must leave the pending legacy migration untouched.
        return {};
    }
}
#endif

} // namespace aether::native_host
