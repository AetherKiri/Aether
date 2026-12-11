#include "advhd_standalone.h"

#include "aether/native_host/metal_provider_gpu.h"
#include "advhd/model_driver.h"
#include "advhd/provider.h"
#include "emote/EmoteSdkBridge.h"
#include "provider_movie_host.h"

namespace aether::native_host {
namespace {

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

} // namespace

void RegisterStandaloneAdvhdRuntime() {
    static const auto provider = [] {
        auto descriptor = aetherkiri::advhd::Provider();
        descriptor.create = Create;
        descriptor.destroy = Destroy;
        return descriptor;
    }();
    aetherkiri::advhd::RegisterModelFactory([](const auto &options, std::string *error) {
        return aetherkiri::advhd::WrapModelPlayer(
            aetherinternal::artemis::runtime::CreateSdkArtemisEmotePlayerBridge(options, error));
    });
    engine_register_runtime_provider(&provider);
}

} // namespace aether::native_host
