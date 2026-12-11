#include "aether/native_host/runtime_session.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/save_locations.h"
#include "alice_save_storage.h"
#include "apple_legacy_save_root.h"
#include "artemis_save_storage.h"
#include "bgi_save_storage.h"
#include "cmvs_save_storage.h"
#include "engine_options.h"
#include "engine_runtime_auto.h"
#include "ons_save_migration.h"
#include "rfvp_save_migration.h"
#include "standalone_runtime_options.h"
#include "wa2_audio_settings.h"

#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
#include "aether/native_host/metal_provider_gpu.h"
#define AETHER_NATIVE_HOST_ARTEMIS_METAL
#endif
#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
#include "engine_api_artemis_fragments.h"
#include "metal_provider_fragment.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_SDL2) || \
    (defined(AETHER_NATIVE_HOST_FLUTTER_IOS) && defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA))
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
#if defined(AETHERKIRI_WITH_NEXAS)
extern "C" void AetherNeXASRegisterRuntime(void);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_QLIE)
extern "C" void AetherInternalRegisterQlieRuntime();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_CMVS)
#include "cmvs_runtime_provider.h"
#elif defined(AETHER_NATIVE_HOST_WITH_ANDROID_CMVS)
#include "android_cmvs.h"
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
#include "aether/native_host/systemc_save_bank.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_MAGES)
#include "mages_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAGES)
#include "android_mages.h"
#include <mutex>
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
#include "siglus_runtime.h"
#endif
#if defined(AETHERKIRI_WITH_VISUALARTS)
#include "visualarts_runtime.h"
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
#elif defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO)
#include "android_majiro.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO) || defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO)
#include "majiro_save_path.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO) || defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO) || \
    ((defined(AETHER_NATIVE_HOST_WITH_KAGUYA) || defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) || \
      defined(AETHER_NATIVE_HOST_WITH_YURIS)) && (defined(__APPLE__) || defined(__ANDROID__))) || \
    defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
#include "AetherGameTextSettings.h"
#endif
#if defined(AETHER_NATIVE_HOST_GAME_TEXT)
#include "aether/native_host/game_text.h"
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
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA_TABLE)
#include "engine_api_provider_media.h"
#endif

#include <algorithm>
#include <atomic>
#include <charconv>
#include <cctype>
#include <cstdlib>
#include <new>
#include <stdexcept>
#include <utility>

namespace aether::native_host {
namespace {

std::atomic<bool> session_active{false};

#if defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS) || \
    ((defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) || defined(AETHER_NATIVE_HOST_WITH_YURIS)) && \
     (defined(__APPLE__) || defined(__ANDROID__)))
std::string PortableLegacyEncoding(const char *root, const char *runtime, [[maybe_unused]] std::string_view storage) {
    if (!root || !*root) return {};
    try {
        const auto game = std::filesystem::u8path(root);
        bool saved_encoding = false;
        auto legacy = aether::text::GameTextSettings::LoadPortableLegacyEncoding(game, runtime, saved_encoding);
#if defined(AETHER_NATIVE_HOST_GAME_TEXT)
        if (!saved_encoding && !storage.empty()) {
            legacy = ReadGameTextFallback(std::filesystem::u8path(storage), game, runtime);
        }
#endif
        return legacy;
    } catch (const std::runtime_error &) {
        // The provider retains its own validation and diagnostics.
        return {};
    }
}
#endif

#if (defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) || defined(AETHER_NATIVE_HOST_WITH_YURIS)) && \
    (defined(__APPLE__) || defined(__ANDROID__))
std::string ResolveScriptEncoding(const char *runtime, const char *root, const char *variable,
                                  std::string_view storage) {
    const auto *value = std::getenv(variable);
    auto encoding = aether::text::GameTextSettings::ScriptEncodingOverride(runtime, value ? value : "");
    return encoding.empty() ? PortableLegacyEncoding(root, runtime, storage) : encoding;
}

engine_result_t ApplyScriptEncoding(engine_handle_t engine, const char *key, const std::string &encoding) {
    if (encoding.empty()) return ENGINE_RESULT_OK;
    const engine_option_t option{key, encoding.c_str()};
    return engine_set_option(engine, &option);
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_YURIS) && (defined(__APPLE__) || defined(__ANDROID__))
engine_result_t ApplyYurisWorkerStepBudget(engine_handle_t engine) {
    const char *environment = std::getenv("AETHERKIRI_YURIS_WORKER_STEP_BUDGET");
    std::string_view value = environment ? environment : "";
    while (!value.empty() && static_cast<unsigned char>(value.front()) <= ' ') value.remove_prefix(1);
    while (!value.empty() && static_cast<unsigned char>(value.back()) <= ' ') value.remove_suffix(1);
    if (value.empty()) return ENGINE_RESULT_OK;
    if (value.front() == '+') {
        value.remove_prefix(1);
        if (value.empty() || value.front() < '0' || value.front() > '9') return ENGINE_RESULT_OK;
    }

    constexpr int min_budget = 256;
    constexpr int max_budget = 65536;
    int budget = 0;
    const char *end = value.data() + value.size();
    const auto parsed = std::from_chars(value.data(), end, budget);
    if (parsed.ptr != end || parsed.ec == std::errc::invalid_argument) return ENGINE_RESULT_OK;
    if (parsed.ec == std::errc::result_out_of_range) {
        budget = value.front() == '-' ? min_budget : max_budget;
    }
    const std::string encoded_budget = std::to_string(std::clamp(budget, min_budget, max_budget));
    const engine_option_t option{"YURIS_WORKER_STEP_BUDGET", encoded_budget.c_str()};
    return engine_set_option(engine, &option);
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAGES)
std::atomic<bool> android_mages_available{false};
#endif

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

#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) && (defined(__APPLE__) || defined(__ANDROID__))
std::string StandaloneSystemCScriptEncoding(const char *root, std::string_view app_storage) {
    return ResolveScriptEncoding("systemc", root, "AETHERKIRI_SYSTEMC_ENCODING", app_storage);
}
#endif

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
#if defined(AETHERKIRI_WITH_NEXAS)
        add("nexas", AetherNeXASRegisterRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_QLIE)
        add("qlie", AetherInternalRegisterQlieRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_CMVS)
        add("cmvs", aetherkiri::cmvs::RegisterRuntimeProvider);
#elif defined(AETHER_NATIVE_HOST_WITH_ANDROID_CMVS)
        if (const auto register_cmvs = AndroidCmvsRegistration()) add("cmvs", register_cmvs);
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
#if defined(AETHER_NATIVE_HOST_WITH_MAGES) && !defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAGES)
        add("mages", aetherkiri::mages::RegisterStandaloneAppleRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SIGLUS)
        add("siglus", aetherkiri::siglus::RegisterRuntimeProvider);
#endif
#if defined(AETHERKIRI_WITH_VISUALARTS)
        aetherkiri::visualarts::RegisterRuntimeProviders();
        ids.insert(ids.end(), {"avg32", "reallive", "uk2"});
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL)
        add("softpal", AetherSoftPalRegisterRuntime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ENTISGLS)
        add("entisgls", [] { engine_register_runtime_provider(AetherEntisGLSProvider()); });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO) || defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO)
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO)
        const auto *majiro = AndroidMajiroProvider();
#else
        const auto *majiro = AetherMajiroProvider();
#endif
        if (majiro) add("majiro", [majiro] {
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MOVIE)
            static const auto provider = [majiro] {
                auto descriptor = *majiro;
                descriptor.provider_user_data = StandaloneProviderMovieHost();
                return descriptor;
            }();
            engine_register_runtime_provider(&provider);
#else
            engine_register_runtime_provider(majiro);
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
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAGES)
    if (android_mages_available.load(std::memory_order_acquire)) {
        static const auto with_mages = [] {
            auto available = ids;
            available.emplace_back("mages");
            return available;
        }();
        return with_mages;
    }
#endif
    return ids;
}

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAGES)
bool RegisterAndroidMages(const std::string &data_directory) {
    // Keep the other providers available while the asset install is retried.
    RegisterProviders();
    static std::mutex mutex;
    std::lock_guard<std::mutex> lock(mutex);
    if (android_mages_available.load(std::memory_order_relaxed)) return true;
    aetherkiri::mages::SetDataDirectory(data_directory);
    if (!aetherkiri::mages::RegisterStandaloneAndroidRuntime()) return false;
    android_mages_available.store(true, std::memory_order_release);
    return true;
}
#endif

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
    return RuntimeWritablePath(route, app_storage, nullptr);
}

std::string RuntimeWritablePath(const LaunchRoute &route, std::string_view app_storage,
                                [[maybe_unused]] const char *managed_library,
                                [[maybe_unused]] const char *prior_game_root) {
#if defined(__linux__) && !defined(__ANDROID__) && \
    (defined(AETHER_NATIVE_HOST_WITH_CMVS) || defined(AETHER_NATIVE_HOST_WITH_BGI))
    bool uses_legacy_root = false;
#if defined(AETHER_NATIVE_HOST_WITH_CMVS)
    uses_legacy_root = route.runtime == "cmvs";
#endif
#if defined(AETHER_NATIVE_HOST_WITH_BGI)
    uses_legacy_root = uses_legacy_root || route.runtime == "bgi";
#endif
    if (uses_legacy_root) {
        const auto storage = std::filesystem::u8path(app_storage);
        if (storage.is_absolute() && storage.filename() == "aether-flutter") {
            // Both providers own the local bank and use the application root
            // for legacy imports and saves from read-only games.
            return (storage.parent_path() / "godot/app_userdata/AetherKiri").u8string();
        }
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC)
    if (route.runtime == "systemc") {
        return SystemCLegacyWritableRoot({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAGES) && defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
    if (route.runtime == "mages") {
        return PrepareMagesWritableRoot(std::filesystem::u8path(route.root),
                                        std::filesystem::u8path(app_storage)).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_CATSYSTEM2) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (route.runtime == "catsystem2") {
        return CatSystem2WritableRoot(std::filesystem::u8path(route.root),
                                      std::filesystem::u8path(app_storage)).u8string();
    }
#endif
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_BGI) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (route.runtime == "bgi") {
        return PrepareAppleBgiWritableRoot({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS) && defined(__EMSCRIPTEN__)
    // Browser RangeFS exposes savedata as a redirect into the persistent
    // bank. The desktop save-location validator rejects symlink paths.
    if (route.runtime == "yuris") {
        return (std::filesystem::u8path(route.root) / "savedata").u8string();
    }
#endif
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (route.runtime == "kaguya") {
        return PrepareKaGuYaWritableRoot({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (route.runtime == "yuris") {
        return PrepareYurisWritableRoot({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KAGUYA)
    if (route.runtime == "kaguya") {
        const auto locations = ResolveSaveLocations({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime});
        const auto bank = locations.for_restore.find("main");
        return locations.restore_error.empty() && bank != locations.for_restore.end()
            ? bank->second.root.u8string() : std::string{};
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO) || defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO)
    if (route.runtime == "majiro") {
        const auto game = std::filesystem::u8path(route.root);
        const auto user = std::filesystem::u8path(app_storage);
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES) && defined(__APPLE__)
        return PrepareMajiroWritableRoot({game, user, route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
#elif defined(AETHER_NATIVE_HOST_WITH_SAVE_ARCHIVES)
        if (managed_library && *managed_library) {
            return PrepareMajiroWritableRoot(game, user, std::filesystem::u8path(managed_library)).u8string();
        }
#endif
        return MajiroSaveRoot(game, user).u8string();
    }
#endif
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_ONSCRIPTER) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (route.runtime == "onscripter") {
        return PrepareAppleOnsWritableRoot({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
#if defined(AETHER_NATIVE_HOST_WITH_QLIE)
    if (route.runtime == "qlie") {
        return PrepareQlieSaveDirectory({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
#if defined(AETHERKIRI_WITH_NEXAS)
    if (route.runtime == "nexas") {
        return PrepareNexasWritableRoot({std::filesystem::u8path(route.root),
            std::filesystem::u8path(app_storage), route.runtime, {}, {}, {}, {},
            managed_library ? std::filesystem::u8path(managed_library) : std::filesystem::path{},
            prior_game_root ? std::filesystem::u8path(prior_game_root) : std::filesystem::path{}}).u8string();
    }
#endif
    if (IsAliceSaveRuntime(route.runtime)) {
        return PrepareAliceWritableRoot({std::filesystem::u8path(route.root),
                                         std::filesystem::u8path(app_storage), route.runtime}).u8string();
    }
#endif
    auto local = LocalGameWritablePath(route);
    return local.empty() ? std::string(app_storage) : local;
}

std::optional<std::string> ResolvePlaybackWritablePath(const LaunchRoute &route,
    std::string_view app_storage, const char *managed_library, const char *prior_game_root) {
#if defined(AETHER_NATIVE_HOST_WITH_ADVHD) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS) && \
    (defined(__APPLE__) || defined(__ANDROID__))
    if (route.runtime == "advhd") {
        const auto legacy = AdvhdLegacySaveRoot(std::filesystem::u8path(route.root),
                                               std::filesystem::u8path(app_storage));
        if (!legacy) return std::nullopt;
        return legacy->u8string();
    }
#endif
    auto writable = RuntimeWritablePath(route, app_storage, managed_library, prior_game_root);
    if (writable.empty()) return std::nullopt;
    return writable;
}

#if defined(__APPLE__)
std::filesystem::path StageRfvpSavesForPlayback([[maybe_unused]] const LaunchRoute &route,
    [[maybe_unused]] const std::filesystem::path &config_root, [[maybe_unused]] const std::filesystem::path &app_storage,
    [[maybe_unused]] const std::filesystem::path &cache_path, [[maybe_unused]] const std::filesystem::path &managed_library,
    [[maybe_unused]] const std::filesystem::path &prior_game_root) {
#if defined(AETHER_NATIVE_HOST_WITH_RFVP) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (route.runtime == "rfvp") {
        const char *encoding = std::getenv("AETHERKIRI_RFVP_ENCODING");
        return StageAppleRfvpSaves({config_root, app_storage, route.runtime, route.entry,
            route.startup_script, {}, encoding ? encoding : "", managed_library, prior_game_root}, cache_path);
    }
#endif
    return {};
}
#endif

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root) {
    return ConfigureStandaloneRuntime(engine, runtime, config_root, {});
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root, std::string_view app_storage) {
    return ConfigureStandaloneRuntime(engine, runtime, config_root, app_storage, nullptr, nullptr);
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, const LaunchRoute &route,
                                          const char *config_root, std::string_view app_storage,
                                          std::string_view kirikiri_plugin_load_mode,
                                          const char *managed_library, const char *prior_game_root) {
    return ConfigureStandaloneRuntime(engine, route, config_root, app_storage, kirikiri_plugin_load_mode,
                                      managed_library, prior_game_root, nullptr);
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, const LaunchRoute &route,
                                          const char *config_root, std::string_view app_storage,
                                          std::string_view kirikiri_plugin_load_mode,
                                          const char *managed_library, const char *prior_game_root,
                                          const char *bundled_font) {
    bool kirikiri = false;
    return ConfigureStandaloneRuntime(engine, route, config_root, app_storage, kirikiri_plugin_load_mode,
                                      managed_library, prior_game_root, bundled_font, kirikiri);
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, const LaunchRoute &route,
                                          const char *config_root, std::string_view app_storage,
                                          std::string_view kirikiri_plugin_load_mode,
                                          const char *managed_library, const char *prior_game_root,
                                          [[maybe_unused]] const char *bundled_font, bool &kirikiri) {
    const auto result = ConfigureStandaloneRuntime(engine, route.runtime, config_root, app_storage,
                                                   managed_library, prior_game_root);
    if (result != ENGINE_RESULT_OK) return result;

    // The legacy engine applies this option immediately. Resolve auto dispatch
    // first so a mixed archive launch never sends it to a different provider.
    kirikiri = route.engine_option == "kirikiri" ||
        (route.engine_option == "auto" && aetherkiri_auto_runtime_matches(route.entry.c_str(), "kirikiri"));
    if (!kirikiri) return ENGINE_RESULT_OK;

#if defined(__APPLE__) || defined(__ANDROID__)
    if (bundled_font && *bundled_font) {
        const auto directory = std::filesystem::u8path(bundled_font).parent_path() / "font-fallbacks";
        std::error_code error;
        const bool installed = std::filesystem::is_regular_file(directory / "aetherkiri-runtime-symbols.ttf", error);
        const auto path = installed ? directory.u8string() : std::string{};
        const engine_option_t fonts{"font_dir", path.c_str()};
        const auto configured = engine_set_option(engine, &fonts);
        if (configured != ENGINE_RESULT_OK) return configured;
    }
#endif

    if (const char *value = std::getenv("AETHERKIRI_PLUGIN_LOAD_MODE"); value && *value) {
        kirikiri_plugin_load_mode = value;
    }
    // Always send Core explicitly so reopening cannot inherit Full from the
    // process-wide compatibility setting left by the preceding title.
    const engine_option_t option{ENGINE_OPTION_PLUGIN_LOAD_MODE,
        kirikiri_plugin_load_mode == ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL
            ? ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL : ENGINE_PLUGIN_LOAD_MODE_KRKRSDL3};
    return engine_set_option(engine, &option);
}

engine_result_t ConfigureStandaloneRuntime(engine_handle_t engine, std::string_view runtime,
                                          const char *config_root, [[maybe_unused]] std::string_view app_storage,
                                          [[maybe_unused]] const char *managed_library,
                                          [[maybe_unused]] const char *prior_game_root) {
    if (runtime == "wa2") {
        const char *value = std::getenv("AETHER_WA2_PATCH_DIR");
        std::string_view path = value ? value : "";
        while (!path.empty() && static_cast<unsigned char>(path.front()) <= ' ') path.remove_prefix(1);
        while (!path.empty() && static_cast<unsigned char>(path.back()) <= ' ') path.remove_suffix(1);
        const std::string patch_dir(path);
        const engine_option_t patch{"wa2.patch_dir", patch_dir.c_str()};
        const auto result = engine_set_option(engine, &patch);
        if (result != ENGINE_RESULT_OK) return result;
        const engine_option_t silent{"wa2.audio.silent", Wa2AudioSilent() ? "1" : "0"};
        return engine_set_option(engine, &silent);
    }
    if (runtime == "onscripter") {
        const char *value = std::getenv("AETHERKIRI_ONS_ENCODING");
        std::string_view encoding = value ? value : "";
        while (!encoding.empty() && static_cast<unsigned char>(encoding.front()) <= ' ') encoding.remove_prefix(1);
        while (!encoding.empty() && static_cast<unsigned char>(encoding.back()) <= ' ') encoding.remove_suffix(1);
        if (encoding.empty()) return ENGINE_RESULT_OK;
        const std::string fallback(encoding);
        const engine_option_t option{"onscripter_encoding", fallback.c_str()};
        return engine_set_option(engine, &option);
    }
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
    if (runtime == "artemis" || runtime == "kirikiri") {
        // Auto detection can select Artemis for a mixed KiriKiri library entry.
        // Cap animation steps after a stall while retaining elapsed script and media time.
        const engine_option_t visual_delta{ENGINE_OPTION_ARTEMIS_MAX_VISUAL_DELTA_MS, "34"};
        const auto result = engine_set_option(engine, &visual_delta);
        if (result != ENGINE_RESULT_OK) return result;
    }
#endif
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if ((runtime == "artemis" || runtime == "kirikiri") && config_root && !app_storage.empty()) {
        namespace fs = std::filesystem;
        const auto original = AppleArtemisLegacySaveRoot({fs::u8path(config_root), fs::u8path(app_storage),
            std::string(runtime), {}, {}, {}, {}, managed_library ? fs::u8path(managed_library) : fs::path{},
            prior_game_root ? fs::u8path(prior_game_root) : fs::path{}}).u8string();
        if (!original.empty()) {
            const engine_option_t legacy{"artemis.legacy_save_root", original.c_str()};
            const auto result = engine_set_option(engine, &legacy);
            if (result != ENGINE_RESULT_OK) return result;
        }
    }
#endif
    if (runtime == "kirikiri") {
        const engine_option_t input{
            ENGINE_OPTION_KIRIKIRI_INPUT_COORDINATES, ENGINE_KIRIKIRI_INPUT_PUBLISHED_FRAME};
        const auto result = engine_set_option(engine, &input);
        if (result != ENGINE_RESULT_OK) return result;
        const engine_option_t renderer{"renderer", "DebugCpu"};
        return engine_set_option(engine, &renderer);
    }
#if defined(AETHER_NATIVE_HOST_WITH_MAJIRO) || defined(AETHER_NATIVE_HOST_WITH_ANDROID_MAJIRO)
    if (runtime == "majiro" && config_root && *config_root) {
        aether::text::GameTextSettings settings;
        try {
            settings = aether::text::GameTextSettings::Load(std::filesystem::u8path(config_root), "majiro");
        } catch (const std::runtime_error &) {
            // Match Godot startup for malformed game text settings.
            return ENGINE_RESULT_OK;
        }
        const engine_option_t encoding{"majiro.encoding", settings.encoding.c_str()};
        const auto result = engine_set_option(engine, &encoding);
        if (result != ENGINE_RESULT_OK) return result;
        const auto font_path = settings.font.u8string();
        const engine_option_t font{"majiro.font", font_path.c_str()};
        return engine_set_option(engine, &font);
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KAGUYA) && (defined(__APPLE__) || defined(__ANDROID__))
    if (runtime == "kaguya" && config_root && *config_root) {
        try {
            const auto settings = aether::text::GameTextSettings::Load(std::filesystem::u8path(config_root), "kaguya");
            if (settings.encoding.empty()) return ENGINE_RESULT_OK;
            const engine_option_t encoding{"kaguya.encoding", settings.encoding.c_str()};
            return engine_set_option(engine, &encoding);
        } catch (const std::runtime_error &) {
            // Preserve the provider's automatic decoding for malformed settings.
            return ENGINE_RESULT_OK;
        }
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMC) && (defined(__APPLE__) || defined(__ANDROID__))
    if (runtime == "systemc") {
        return ApplyScriptEncoding(engine, "SYSTEMC_SCRIPT_ENCODING", StandaloneSystemCScriptEncoding(config_root, app_storage));
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_YURIS) && (defined(__APPLE__) || defined(__ANDROID__))
    if (runtime == "yuris") {
        const auto result = ApplyScriptEncoding(engine, "YURIS_SCRIPT_ENCODING",
            ResolveScriptEncoding("yuris", config_root, "AETHERKIRI_YURIS_ENCODING", app_storage));
        if (result != ENGINE_RESULT_OK) return result;
        return ApplyYurisWorkerStepBudget(engine);
    }
#endif
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_BGI) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (runtime == "bgi" && !app_storage.empty()) {
        const auto source = AppleBgiLegacyUserData(std::filesystem::u8path(app_storage)).u8string();
        if (!source.empty()) {
            const engine_option_t legacy{"bgi_legacy_user_data", source.c_str()};
            return engine_set_option(engine, &legacy);
        }
    }
#endif
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_CMVS) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (runtime == "cmvs" && config_root && !app_storage.empty()) {
        namespace fs = std::filesystem;
        const auto original = AppleCmvsLegacySaveRoot({fs::u8path(config_root), fs::u8path(app_storage),
            std::string(runtime), {}, {}, {}, {}, managed_library ? fs::u8path(managed_library) : fs::path{},
            prior_game_root ? fs::u8path(prior_game_root) : fs::path{}}).u8string();
        if (!original.empty()) {
            const engine_option_t legacy{"cmvs.legacy_save_root", original.c_str()};
            return engine_set_option(engine, &legacy);
        }
    }
#endif
    if (runtime == "rfvp") {
        const engine_option_t config{"rfvp_config_root", config_root};
        const auto result = engine_set_option(engine, &config);
        if (result != ENGINE_RESULT_OK) return result;
#if defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
        const auto *value = std::getenv("AETHERKIRI_RFVP_ENCODING");
        auto encoding = RfvpEncodingOption(value ? value : "");
        if (encoding.empty()) encoding = RfvpEncodingOption(PortableLegacyEncoding(config_root, "rfvp", app_storage));
        if (!encoding.empty()) {
            const engine_option_t fallback{"rfvp_encoding", encoding.c_str()};
            const auto configured = engine_set_option(engine, &fallback);
            if (configured != ENGINE_RESULT_OK) return configured;
        }
#endif
    }
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_SOFTPAL) && defined(AETHER_NATIVE_HOST_WITH_SAVE_LOCATIONS)
    if (runtime == "softpal" && !app_storage.empty()) {
        const auto original = AppleGodotUserRoot(std::filesystem::u8path(app_storage)).u8string();
        if (!original.empty()) {
            const engine_option_t legacy{"softpal.legacy_save_root", original.c_str()};
            const auto configured = engine_set_option(engine, &legacy);
            if (configured != ENGINE_RESULT_OK) return configured;
        }
    }
#endif
    if (runtime == "rfvp" || runtime == "softpal") {
        const engine_option_t saves{"aether.game_local_saves", "1"};
        return engine_set_option(engine, &saves);
    }
    return ENGINE_RESULT_OK;
}

RuntimeSession::~RuntimeSession() {
    Close();
}

void RuntimeSession::ProviderMovieSessionDeleter::operator()(ProviderMovieSession *movies) const {
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL_MOVIES)
    delete movies;
#else
    (void)movies;
#endif
}

engine_result_t RuntimeSession::Create(const engine_create_desc_t &description) {
    if (session_active.exchange(true)) {
        return ENGINE_RESULT_INVALID_STATE;
    }

#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_SDL2) || \
    (defined(AETHER_NATIVE_HOST_FLUTTER_IOS) && defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA))
    // Flutter starts the app outside SDL's platform entry point.
    SDL_SetMainReady();
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ANDROID_SDL2)
    // Use native audio because Flutter has no SDLActivity Java audio bridge.
    SDL_SetHintWithPriority(SDL_HINT_AUDIODRIVER, "openslES", SDL_HINT_OVERRIDE);
#endif
    RegisterProviders();
#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
    // A loose project can take the default KiriKiri/auto route and still
    // select Artemis. Dispatch hands this table only to the selected provider.
    artemis_fragments_ = NewArtemisMetalFragments();
    if (!artemis_fragments_) {
        session_active.store(false);
        return ENGINE_RESULT_INTERNAL_ERROR;
    }
    auto scoped = description;
    auto shader = ArtemisMetalFragmentHost(*artemis_fragments_);
    scoped.reserved_u64[1] = aetherkiri::runtime::kFlutterArtemisFragmentsCookie;
    scoped.reserved_ptr[1] = &shader;
    const auto result = engine_create(&scoped, &handle_);
#else
    const auto result = engine_create(&description, &handle_);
#endif
    if (result != ENGINE_RESULT_OK) {
        artemis_fragments_.reset();
        session_active.store(false);
    }
    return result;
}

engine_result_t RuntimeSession::Create(const engine_create_desc_t &description, std::string_view runtime) {
#if defined(AETHERKIRI_WITH_NEXAS)
    if (runtime == "nexas") {
        auto scoped = description;
        scoped.reserved_u64[0] |= ENGINE_CREATE_FEATURE_MOVIE_OPTIONS_V1;
        return Create(scoped);
    }
#endif
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MEDIA_TABLE)
    auto with_media = description;
    with_media.reserved_u64[0] = aetherkiri::runtime::kFlutterProviderMediaCookie;
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL_MOVIES)
    if (runtime == "softpal") {
        decltype(softpal_movies_) movies(new (std::nothrow) ProviderMovieSession());
        if (!movies) return ENGINE_RESULT_INTERNAL_ERROR;
        auto callbacks = movies->Host();
        with_media.reserved_ptr[0] = &callbacks;
        const auto result = Create(with_media);
        if (result == ENGINE_RESULT_OK) softpal_movies_ = std::move(movies);
        return result;
    }
#endif
    if (runtime == "exhibit") {
        with_media.reserved_ptr[0] = StandaloneProviderMovieHost();
        return Create(with_media);
    }
#else
    (void)runtime;
#endif
    return Create(description);
}

bool RuntimeSession::PrepareArtemisMetal(std::string_view engine_option, const char *entry) {
#if defined(__APPLE__) && defined(AETHER_NATIVE_HOST_WITH_ARTEMIS)
    const bool artemis = engine_option == "artemis" ||
        (engine_option == "auto" && aetherkiri_auto_runtime_matches(entry, "artemis"));
#if defined(AETHER_NATIVE_HOST_ARTEMIS_METAL)
    if (artemis && handle_ && !artemis_metal_ && BeginArtemisMetalGpu()) {
        const engine_option_t output{ENGINE_OPTION_FRAME_OUTPUT, ENGINE_FRAME_OUTPUT_RAW_SOURCE};
        // The texture callback reports the source serial even in surface mode.
        // Match the raw CPU fallback and keep input coordinates in that basis.
        artemis_metal_ = engine_set_option(handle_, &output) == ENGINE_RESULT_OK;
        if (!artemis_metal_) EndArtemisMetalGpu();
    }
#endif
    return artemis;
#else
    (void)engine_option;
    (void)entry;
    return false;
#endif
}

void RuntimeSession::SetProviderMoviesPaused(bool paused) {
#if defined(AETHER_NATIVE_HOST_WITH_SOFTPAL_MOVIES)
    if (softpal_movies_) softpal_movies_->SetPaused(paused);
#else
    (void)paused;
#endif
}

engine_result_t RuntimeSession::Close() {
    if (handle_ == nullptr) {
        return ENGINE_RESULT_OK;
    }
    const auto result = engine_destroy(std::exchange(handle_, nullptr));
    artemis_fragments_.reset();
    softpal_movies_.reset();
#if defined(AETHER_NATIVE_HOST_ARTEMIS_METAL)
    if (std::exchange(artemis_metal_, false)) EndArtemisMetalGpu();
#endif
    session_active.store(false);
    return result;
}

} // namespace aether::native_host
