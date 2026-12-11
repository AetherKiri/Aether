#include "aether/native_host/runtime_session.h"
#include "aether/native_host/launch_router.h"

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
#if defined(AETHER_NATIVE_HOST_WITH_PROVIDER_MOVIE)
#include "provider_movie_host.h"
#endif
#endif

#include <algorithm>
#include <atomic>
#include <cctype>
#include <utility>

namespace aether::native_host {
namespace {

std::atomic<bool> session_active{false};

} // namespace

const std::vector<std::string> &RegisterProviders() {
    static const auto ids = [] {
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
