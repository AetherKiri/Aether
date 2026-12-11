#include "aether/native_host/runtime_session.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/save_locations.h"

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_SDL2)
#include <SDL.h>
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ONSCRIPTER)
#include "onscripter_runtime.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_SYSTEM3)
#include "system3_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM35)
#include "xsystem35_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM4)
#include "xsystem4_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_RFVP)
#include "rfvp_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_EXHIBIT)
#include "exhibit_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_CMVS)
#include "cmvs_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL)
extern "C" void AetherSoftPalRegisterRuntime();
#endif

#if defined(AETHER_NATIVE_HOST_WITH_BGI)
#include "bgi_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD)
#include "advhd_standalone.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
#include "escude/provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KAGUYA)
#include "kaguya/provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
#include "yuris_runtime_provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC)
#include "systemc/provider.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_MAGES)
#include "mages_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
#include "siglus_runtime.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ENTISGLS)
#include "entisgls/provider.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI)
extern "C" engine_result_t aether_krkr2_install_legacy_services();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_CATSYSTEM2)
extern "C" void AetherInternalRegisterCatSystem2Runtime();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
extern "C" void AetherInternalRegisterArtemisRuntime();
#endif

#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO)
#include "majiro_provider.h"
#include "majiro_save_path.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_N2SYSTEM)
#include "n2system_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_WA2)
extern "C" void AetherInternalRegisterWa2Runtime();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MINORI)
extern "C" engine_result_t aetherkiri_minori_register_runtime_provider();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMNNN)
#include "systemnnn_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MOVIE)
#include "provider_movie_host.h"
#endif

#include <algorithm>
#include <atomic>
#include <cctype>
#include <utility>

namespace aether::native_host {
namespace {

std::atomic<bool> session_active{false};

#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE) || defined(AETHER_NATIVE_HOST_WITH_KAGUYA)
template<const engine_runtime_provider_v1_t &(*Provider)()>
void RegisterProviderWithMovieHost() {
    static const auto provider = [] {
        auto descriptor = Provider();
        descriptor.create = [](void *data, const engine_runtime_host_v1_t *host,
                               const engine_create_desc_t *description, void **runtime) {
            const auto create = Provider().create;
            if (!host || host->struct_size < sizeof(*host)) return create(data, host, description, runtime);
            // The provider copies the host services during create.
            auto services = *host;
            services.reserved_ptr[1] = StandaloneProviderMovieHost();
            return create(data, &services, description, runtime);
        };
        return descriptor;
    }();
    engine_register_runtime_provider(&provider);
}
#endif

} // namespace

const std::vector<std::string> &RegisterProviders() {
    static const auto ids = [] {
        const auto registered = RegisteredLaunchProviders();
        std::vector<std::string> ids;
#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI)
        if (aether_krkr2_install_legacy_services() == ENGINE_RESULT_OK) {
            ids.emplace_back("kirikiri");
        }
#endif
        // Godot registers Providers in its existing dispatch order. Standalone
        // hosts register the linked Providers that are still missing here.
        [[maybe_unused]] const auto add = [&](const char *id, auto register_provider) {
            if (std::find(registered.begin(), registered.end(), id) == registered.end()) {
                register_provider();
            }
            ids.emplace_back(id);
        };
#if defined(AETHER_NATIVE_HOST_WITH_CATSYSTEM2)
        add("catsystem2", AetherInternalRegisterCatSystem2Runtime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
        add("artemis", AetherInternalRegisterArtemisRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_WA2)
        add("wa2", AetherInternalRegisterWa2Runtime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ONSCRIPTER)
        add("onscripter", aetherkiri::onscripter::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMNNN)
        add("systemnnn", [] {
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MOVIE)
            aether::systemnnn::RegisterProvider(StandaloneProviderMovieHost());
#else
            aether::systemnnn::RegisterProvider();
#endif
        });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEM3)
        add("system3", aetherkiri_system3_register_runtime_provider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM35)
        add("xsystem35", aetherkiri_xsystem35_register_runtime_provider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM4)
        add("xsystem4", aetherkiri_xsystem4_register_runtime_provider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_RFVP)
        add("rfvp", aetherkiri::rfvp::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_EXHIBIT)
        add("exhibit", aetherkiri::exhibit::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_CMVS)
        add("cmvs", aetherkiri::cmvs::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_BGI)
        add("bgi", aetherkiri::bgi::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD)
        add("advhd", RegisterStandaloneAdvhdRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ESCUDE)
        add("escude", RegisterProviderWithMovieHost<aetherkiri::escude::Provider>);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KAGUYA)
        add("kaguya", RegisterProviderWithMovieHost<aetherkiri::kaguya::Provider>);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS)
        add("yuris", aetherkiri::yuris::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC)
        add("systemc", [] { engine_register_runtime_provider(&aetherkiri::systemc::Provider()); });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAGES)
        add("mages", aetherkiri::mages::RegisterStandaloneMacRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
        add("siglus", aetherkiri::siglus::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL)
        add("softpal", AetherSoftPalRegisterRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ENTISGLS)
        add("entisgls", [] { engine_register_runtime_provider(AetherEntisGLSProvider()); });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO)
        add("majiro", [] {
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MOVIE)
            static const auto provider = [] {
                auto descriptor = *AetherMajiroProvider();
                descriptor.provider_user_data = StandaloneProviderMovieHost();
                return descriptor;
            }();
            engine_register_runtime_provider(&provider);
#else
            engine_register_runtime_provider(AetherMajiroProvider());
#endif
        });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_N2SYSTEM)
        add("n2system", aetherkiri::n2system::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MINORI)
        add("minori", aetherkiri_minori_register_runtime_provider);
#endif
        const auto available = RegisteredLaunchProviders();
        ids.erase(std::remove_if(ids.begin(), ids.end(), [&](const auto &id) {
            return std::find(available.begin(), available.end(), id) == available.end();
        }), ids.end());
        return ids;
    }();
    return ids;
}

bool SupportsRuntime(std::string_view runtime) {
    const auto &ids = RegisterProviders();
    return std::find(ids.begin(), ids.end(), runtime) != ids.end();
}

bool UseNativeSession(std::string_view runtime, std::string_view selection, bool prerelease) {
    return SupportsRuntime(runtime) &&
           (selection == "Native Session" || (selection == "Godot Native" && prerelease));
}

bool RuntimeRequestedExit(std::string_view message) {
    // These are the termination messages recognized by the existing Godot host.
    std::string lower(message);
    std::transform(lower.begin(), lower.end(), lower.begin(),
                   [](unsigned char c) { return std::tolower(c); });
    return lower.find("runtime requested termination") != std::string::npos ||
           lower.find("runtime has been terminated") != std::string::npos;
}

std::string RuntimeWritablePath(const LaunchRoute &route, std::string_view app_storage) {
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC)
    if (route.runtime == "systemc") {
        return SystemCLegacyWritableRoot(std::filesystem::u8path(route.root),
                                        std::filesystem::u8path(app_storage)).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAGES) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
    if (route.runtime == "mages") {
        return PrepareMagesWritableRoot(std::filesystem::u8path(route.root),
                                        std::filesystem::u8path(app_storage)).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KAGUYA) || defined(AETHER_NATIVE_HOST_WITH_YURIS)
    if (route.runtime == "kaguya" || route.runtime == "yuris") {
        const auto locations = ResolveSaveLocations({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime});
        const auto bank = locations.for_restore.find("main");
        return locations.restore_error.empty() && bank != locations.for_restore.end()
            ? bank->second.root.u8string() : std::string{};
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO)
    if (route.runtime == "majiro") {
        return MajiroSaveRoot(std::filesystem::u8path(route.root),
                              std::filesystem::u8path(app_storage)).u8string();
    }
#endif
    auto local = LocalGameWritablePath(route);
    return local.empty() ? std::string(app_storage) : local;
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root) {
    if (runtime == "kirikiri") {
        const engine_option_t renderer{"renderer", "DebugCpu"};
        return engine_set_option(engine, &renderer);
    }
    if (runtime == "rfvp") {
        const engine_option_t config{"rfvp_config_root", config_root};
        const auto result = engine_set_option(engine, &config);
        if (result != ENGINE_RESULT_OK) return result;
    }
    if (runtime == "rfvp" || runtime == "softpal") {
        const engine_option_t saves{"aether.game_local_saves", "1"};
        return engine_set_option(engine, &saves);
    }
    return ENGINE_RESULT_OK;
}

RuntimeSession::~RuntimeSession() {
    Close();
}

engine_result_t RuntimeSession::Create(const engine_create_desc_t &description) {
    if (session_active.exchange(true)) {
        return ENGINE_RESULT_INVALID_STATE;
    }

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_SDL2)
    // Flutter owns the Android activity, so SDL has no SDLActivity entry point
    // or Java audio bridge. Providers can use a native audio device.
    SDL_SetMainReady();
    SDL_SetHintWithPriority(SDL_HINT_AUDIODRIVER, "openslES", SDL_HINT_OVERRIDE);
#endif
    RegisterProviders();
    const auto result = engine_create(&description, &handle_);
    if (result != ENGINE_RESULT_OK) {
        session_active.store(false);
    }
    return result;
}

engine_result_t RuntimeSession::Close() {
    if (handle_ == nullptr) {
        return ENGINE_RESULT_OK;
    }
    const auto result = engine_destroy(std::exchange(handle_, nullptr));
    session_active.store(false);
    return result;
}

} // namespace aether::native_host
