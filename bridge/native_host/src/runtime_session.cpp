#include "aether/native_host/runtime_session.h"
#include "aether/native_host/launch_router.h"
#if defined(AETHER_NATIVE_HOST_WITH_LUCA)
extern "C" void AetherLucaRegisterRuntime();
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
#if defined(AETHER_NATIVE_HOST_WITH_SHIINARIO)
#include "shiinario_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_LIVEMAKER)
#include "livemaker_runtime.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_KRKR2)
extern "C" engine_result_t aether_krkr2_install_legacy_services(void);
#endif

#include <algorithm>
#include <atomic>
#include <utility>

namespace aether::native_host {
namespace {

std::atomic<bool> session_active{false};
bool kirikiri_services_installed = false;

} // namespace

void EnableKirikiriSession() {
    kirikiri_services_installed = true;
}

const std::vector<std::string> &RegisterProviders() {
    static const auto ids = [] {
#if defined(AETHER_NATIVE_HOST_WITH_KRKR2)
        if (aether_krkr2_install_legacy_services() == ENGINE_RESULT_OK) EnableKirikiriSession();
#endif
        const auto registered = RegisteredLaunchProviders();
        std::vector<std::string> ids;
        // Godot registers Providers in its existing dispatch order. Standalone
        // hosts register the linked Providers that are still missing here.
        [[maybe_unused]] const auto add = [&](const char *id, auto register_provider) {
            if (std::find(registered.begin(), registered.end(), id) == registered.end()) {
                register_provider();
            }
            ids.emplace_back(id);
        };
#if defined(AETHER_NATIVE_HOST_WITH_WA2)
        add("wa2", AetherInternalRegisterWa2Runtime);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ONSCRIPTER)
        add("onscripter", aetherkiri::onscripter::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMNNN)
        add("systemnnn", aether::systemnnn::RegisterProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SHIINARIO)
        add("shiinario", aether::shiinario::RegisterProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_LIVEMAKER)
        add("livemaker", aether::livemaker::RegisterProvider);
#endif
        if (kirikiri_services_installed) ids.emplace_back("kirikiri");
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEM3)
        add("system3", [] {
            return engine_register_runtime_provider(
                aetherkiri_system3_get_runtime_provider());
        });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_XSYSTEM35)
        add("xsystem35", [] {
            return engine_register_runtime_provider(
                aetherkiri_xsystem35_get_runtime_provider());
        });
#endif
#if defined(AETHER_NATIVE_HOST_WITH_N2SYSTEM)
        add("n2system", aetherkiri::n2system::RegisterRuntimeProvider);
#endif
#if defined(AETHER_NATIVE_HOST_WITH_LUCA)
        add("luca", AetherLucaRegisterRuntime);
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
           (selection == "Native Session" ||
            (selection == "Godot Native" && PreferNativeSession(runtime, prerelease)));
}

RuntimeSession::~RuntimeSession() {
    Close();
}

engine_result_t RuntimeSession::Create(const engine_create_desc_t &description) {
    if (session_active.exchange(true)) {
        return ENGINE_RESULT_INVALID_STATE;
    }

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
