#include "aether/native_host/tyrano_launch.h"

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/save_locations.h"
#include "tyrano_asar.h"

#include <cstring>
#include <nlohmann/json.hpp>
#include <new>

aether_tyrano_launch_job *aether_tyrano_launch_job_create() {
    return new (std::nothrow) aether_tyrano_launch_job;
}

void aether_tyrano_launch_job_destroy(aether_tyrano_launch_job *job) {
    delete job;
}

void aether_tyrano_launch_job_cancel(aether_tyrano_launch_job *job) {
    if (job) job->cancelled.store(true);
}

int aether_tyrano_launch_job_progress(const aether_tyrano_launch_job *job) {
    return job ? job->progress.load() : -1;
}

namespace {

char *PrepareLaunch(aether_tyrano_launch_job *job, const char *game_root,
                    const char *user_root, const char *managed_library) {
    using namespace aether::native_host;
    namespace fs = std::filesystem;
    using nlohmann::json;
    if (!game_root || !user_root) return nullptr;
    const auto failure = [](const char *reason) { return strdup(json{{"error", reason}}.dump().c_str()); };
    try {
        if (job && job->cancelled.load()) return failure("cancelled");
        const LaunchCapabilities capabilities{{}, {}, {"tyranoscript"}, false, job != nullptr};
        const LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto route = ResolveLaunch(environment, {LaunchSource::Library, game_root});
        if (route.player != "tyranoscript")
            return failure("invalid_project");
        if (route.host != LaunchHost::Dedicated) {
            return failure(LaunchReasonName(route.reason));
        }

        const auto root = fs::u8path(route.root);
        const auto relative_entry = fs::u8path(route.entry);
        const auto requested = root / relative_entry;
        const auto relative = fs::canonical(requested).lexically_relative(fs::canonical(root));
        if (relative.empty() || *relative.begin() == ".." || !fs::is_regular_file(requested))
            return failure("invalid_project");
        auto entry = requested;
        if (job && requested.extension() == ".asar") {
            const auto cache = PrepareRuntimeGameCache(user_root, game_root, managed_library);
            if (cache.empty()) return failure("asar_preparation_failed");
            entry = PrepareTyranoAsar(root, relative_entry, fs::u8path(cache), *job);
            if (job->cancelled.load()) return failure("cancelled");
            if (entry.empty()) return failure("asar_preparation_failed");
        }
        if (job && job->cancelled.load()) return failure("cancelled");
        const auto storage = PrepareTyranoStorage(root, fs::u8path(user_root));
        if (storage.empty())
            return failure("storage_unavailable");
        return strdup(json{{"entry", entry.u8string()}, {"storage", storage.u8string()}}.dump().c_str());
    } catch (...) {
        return nullptr;
    }
}

} // namespace

char *aether_tyrano_prepare_launch(const char *game_root, const char *user_root) {
    return PrepareLaunch(nullptr, game_root, user_root, nullptr);
}

char *aether_tyrano_prepare_launch_with_job(aether_tyrano_launch_job *job, const char *game_root,
                                           const char *user_root, const char *managed_library) {
    return job ? PrepareLaunch(job, game_root, user_root, managed_library) : nullptr;
}
