#include "aether/native_host/runtime_session.h"
#include "aether/native_host/launch_router.h"

#if defined(AETHER_NATIVE_HOST_WITH_ONSCRIPTER)
#include "onscripter_runtime.h"
#endif

#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMNNN)
#include "systemnnn_runtime.h"
#endif

#include <algorithm>
#include <atomic>
#include <utility>

namespace aether::native_host {
namespace {

std::atomic<bool> session_active{false};

} // namespace

const std::vector<std::string> &RegisterProviders() {
    static const auto ids = [] {
        std::vector<std::string> candidates;
#if defined(AETHER_NATIVE_HOST_WITH_ONSCRIPTER)
        aetherkiri::onscripter::RegisterRuntimeProvider();
        candidates.emplace_back("onscripter");
#endif
#if defined(AETHER_NATIVE_HOST_WITH_SYSTEMNNN)
        aether::systemnnn::RegisterProvider();
        candidates.emplace_back("systemnnn");
#endif
        const auto registered = RegisteredLaunchProviders();
        candidates.erase(std::remove_if(candidates.begin(), candidates.end(), [&](const auto &id) {
            return std::find(registered.begin(), registered.end(), id) == registered.end();
        }), candidates.end());
        return candidates;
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
