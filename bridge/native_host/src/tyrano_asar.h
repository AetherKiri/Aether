#pragma once

#include <atomic>
#include <filesystem>

struct aether_tyrano_launch_job {
    std::atomic_bool cancelled{false};
    std::atomic_int progress{-1};
};

namespace aether::native_host {

// A completed, independently validated HTML project in the game cache.
std::filesystem::path PrepareTyranoAsar(const std::filesystem::path &game_root,
                                        const std::filesystem::path &relative_archive,
                                        const std::filesystem::path &game_cache,
                                        aether_tyrano_launch_job &job);

} // namespace aether::native_host
