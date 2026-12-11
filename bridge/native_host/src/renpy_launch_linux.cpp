#include "aether/native_host/renpy_launch_linux.h"

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/save_locations.h"

#include <cstdlib>
#include <fstream>
#include <nlohmann/json.hpp>
#include <unistd.h>

namespace aether::native_host {
namespace fs = std::filesystem;

LinuxRenpyLaunch PrepareLinuxRenpyLaunch(const char *game_root, const fs::path &app_storage,
                                        const fs::path &legacy_storage, const fs::path &sdk,
                                        const fs::path &data) {
    try {
        const LaunchCapabilities capabilities{{}, {}, {"renpy"}, false};
        const LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        const auto route = ResolveLaunch(environment, {LaunchSource::Library, game_root});
        if (route.player != "renpy" || route.host != LaunchHost::Dedicated) return {{}, "invalid_project"};

        const auto root = fs::u8path(route.root);
        const auto game = root / fs::u8path(route.entry);
        const auto relative = fs::canonical(game).lexically_relative(fs::canonical(root));
        if (relative.empty() || relative.is_absolute() || *relative.begin() == ".." || !fs::is_directory(game)) {
            return {{}, "invalid_project"};
        }

        const auto storage = PrepareRenpyStorage(root, app_storage, legacy_storage);
        if (storage.empty()) return {{}, "storage_unavailable"};

        const auto cache = PrepareRuntimeGameCache(app_storage.c_str(), game_root, nullptr);
        if (cache.empty()) return {{}, "session_unavailable"};
        const auto parent = fs::u8path(cache) / "renpy";
        fs::create_directory(parent);
        if (fs::is_symlink(fs::symlink_status(parent))) return {{}, "session_unavailable"};
        auto pattern = (parent / "session-XXXXXX").string();
        if (!mkdtemp(pattern.data())) return {{}, "session_unavailable"};
        const auto session = fs::u8path(pattern);
        for (const char *name : {"embedded.py", "host.py", "overlay.rpy"}) {
            fs::copy_file(data / "renpy-host" / name, session / name);
        }

        const auto manifest = session / "manifest.json";
        const nlohmann::json config{
            {"sdk", sdk.string()}, {"root", root.string()}, {"game", game.string()}, {"saves", storage.string()},
            {"ui_font", (data / "aetherkiri-runtime-cjk.otf").string()},
            {"embedded", true}, {"forward_input", false}, {"parent_pid", getpid()},
        };
        std::ofstream stream(manifest);
        stream.exceptions(std::ios::badbit | std::ios::failbit);
        stream << config;
        stream.close();
        return {manifest, {}};
    } catch (...) {
        return {{}, "session_unavailable"};
    }
}

} // namespace aether::native_host
