#include "engine_runtime_provider.h"
#include "gles_model_gpu.h"

#include <cstring>
#include <new>
#include <unordered_map>

namespace {
using aether::native_host::GlesModelGpu;
using Provider = engine_runtime_provider_v1_t;

const Provider *original_provider = nullptr;
std::mutex sessions_mutex;
std::unordered_map<void *, std::unique_ptr<GlesModelGpu>> sessions;

GlesModelGpu *GpuFor(void *runtime) {
    std::lock_guard guard(sessions_mutex);
    const auto entry = sessions.find(runtime);
    return entry != sessions.end() ? entry->second.get() : nullptr;
}

engine_result_t Create(void *data, const engine_runtime_host_v1_t *host,
                       const engine_create_desc_t *desc, void **runtime) {
    std::unique_ptr<GlesModelGpu> gpu;
    try {
        gpu = GlesModelGpu::Create();
    } catch (const std::bad_alloc &) {
        // The EGL adapter is optional. Keep the provider's CPU session.
    }
    static auto fragments = GlesModelGpu::ArtemisFragmentHost();
    const auto result = [&] {
        GlesModelGpu::Scope scope(gpu.get());
        if (!host || !scope) return original_provider->create(data, host, desc, runtime);
        // The pinned Artemis provider copies the host descriptor on create.
        auto scoped_host = *host;
        scoped_host.reserved_ptr[0] = &fragments;
        return original_provider->create(data, &scoped_host, desc, runtime);
    }();
    if (result == ENGINE_RESULT_OK && runtime && *runtime && gpu) {
        try {
            std::lock_guard guard(sessions_mutex);
            sessions.emplace(*runtime, std::move(gpu));
        } catch (const std::bad_alloc &) {
            // An untracked session can continue without EGL.
        }
    }
    return result;
}

void Destroy(void *runtime) {
    std::unique_ptr<GlesModelGpu> gpu;
    {
        std::lock_guard guard(sessions_mutex);
        auto entry = sessions.extract(runtime);
        if (entry) gpu = std::move(entry.mapped());
    }
    // The ABI has already joined OpenGame. Keep the model resources accessible
    // while the provider destroys layers, including partially opened games.
    GlesModelGpu::Scope scope(gpu.get());
    original_provider->destroy(runtime);
}

engine_result_t Open(void *runtime, const char *root, const char *startup) {
    GlesModelGpu::Scope scope(GpuFor(runtime), GlesModelGpu::Scope::Access::Startup);
    return original_provider->open_game(runtime, root, startup);
}

template <auto Callback, typename... Args>
engine_result_t WithGpu(void *runtime, Args... args) {
    GlesModelGpu::Scope scope(GpuFor(runtime));
    return (original_provider->*Callback)(runtime, args...);
}

Provider Wrap(const Provider &original) {
    Provider provider = original;
    provider.create = Create;
    provider.destroy = Destroy;
    provider.open_game = Open;
    provider.tick = &WithGpu<&Provider::tick>;
    if (original.pause) provider.pause = &WithGpu<&Provider::pause>;
    if (original.resume) provider.resume = &WithGpu<&Provider::resume>;
    if (original.set_option) provider.set_option = &WithGpu<&Provider::set_option>;
    if (original.set_surface_size) provider.set_surface_size = &WithGpu<&Provider::set_surface_size>;
    if (original.read_frame_rgba) provider.read_frame_rgba = &WithGpu<&Provider::read_frame_rgba>;
    if (original.send_input) provider.send_input = &WithGpu<&Provider::send_input>;
    if (original.submit_platform_response) {
        provider.submit_platform_response = &WithGpu<&Provider::submit_platform_response>;
    }
    return provider;
}
} // namespace

// Only the pinned Artemis provider's registration call uses this entry point.
extern "C" __attribute__((visibility("hidden"))) engine_result_t aether_android_register_artemis_provider(
    const engine_runtime_provider_v1_t *provider) {
    if (!provider || provider->struct_size != sizeof(Provider) ||
        !provider->runtime_id_utf8 || std::strcmp(provider->runtime_id_utf8, "artemis") != 0 ||
        !provider->create || !provider->destroy || !provider->open_game || !provider->tick) {
        return engine_register_runtime_provider(provider);
    }
    static const Provider wrapped = [&] {
        original_provider = provider;
        return Wrap(*provider);
    }();
    return engine_register_runtime_provider(provider == original_provider ? &wrapped : provider);
}

// The private Cubism translation unit uses this getter. The process-wide
// Godot callbacks and the getters used by other runtimes keep their ABI.
__attribute__((visibility("hidden"))) const TVPGodotGpuBridgeCallbacks *TVPAndroidArtemisCubismGpuBridgeGet() {
    if (const auto *local = GlesModelGpu::Callbacks()) return local;
    return TVPGodotGpuBridgeGet();
}
