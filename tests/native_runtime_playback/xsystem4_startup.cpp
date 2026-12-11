#include "aether/native_host/runtime_playback.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_session.h"
#include "../xsystem4_native/lifecycle_fixture.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>

namespace {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

struct Scratch {
    const fs::path path = fs::temp_directory_path() /
        ("aether-xsystem4-startup-" + std::to_string(Clock::now().time_since_epoch().count()));
    Scratch() { fs::create_directory(path); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(path, error);
    }
};

aether_runtime_playback_state StartupResult(aether_runtime_playback *player) {
    const auto deadline = Clock::now() + 5s;
    do {
        const auto state = aether_runtime_playback_tick(player);
        if (state != AETHER_RUNTIME_OPENING) return state;
        std::this_thread::sleep_for(15ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("System 4 startup did not complete.");
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 2) {
        std::cerr << "Usage: aether-xsystem4-startup-contract FONT\n";
        return 2;
    }
    try {
        Scratch scratch;
        const auto game = scratch.path / "game";
        fs::create_directory(game);
        std::ofstream(game / "System40.ini")
            << "GameName = \"Lifecycle\"\nCodeName = \"lifecycle.ain\"\n"
               "ViewWidth = 64\nViewHeight = 64\n";
        const auto path = game.u8string();
        const auto storage = (scratch.path / "support").u8string();
        std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player{
            aether_runtime_playback_create(), aether_runtime_playback_destroy};
        if (!player) throw std::runtime_error("Could not allocate the native player.");

        auto check = [&](bool returns, bool fatal) {
            aether::tests::system4::WriteLifecycleFixture(game, 0, returns, fatal);
            if (!aether_runtime_playback_open(player.get(), path.c_str(), nullptr, storage.c_str(), argv[1])) {
                throw std::runtime_error(aether_runtime_playback_error(player.get()));
            }
            const auto state = StartupResult(player.get());
            const char *message = aether_runtime_playback_error(player.get());
            if (fatal) {
                if (state != AETHER_RUNTIME_FAILED || !message ||
                    std::string_view(message).find("Unimplemented syscall") == std::string_view::npos) {
                    throw std::runtime_error("System 4 startup failure lost its VM diagnostic.");
                }
            } else if (state != AETHER_RUNTIME_FINISHED || message) {
                throw std::runtime_error("Expected clean startup exit, got state " + std::to_string(state) +
                    (message ? std::string(": ") + message : ""));
            }
        };
        check(false, false);
        check(false, true);
        check(true, false);

        // Keep an authored VM active at its platform dialog while checking the
        // native modifier protocol from startup through both kinds of close.
        aether::tests::system4::WriteLifecycleFixture(game, 0, false, false, 0);
        if (!aether_runtime_playback_open(player.get(), path.c_str(), nullptr, storage.c_str(), argv[1])) {
            throw std::runtime_error(aether_runtime_playback_error(player.get()));
        }
        const char *snapshot = nullptr;
        const auto modifier = [&](const char *operation, const char *value = nullptr, const char *profile = nullptr) {
            return aether_runtime_playback_xsystem_modifier(player.get(), operation, value, profile, &snapshot);
        };
        if (modifier("read") || !modifier("open") || snapshot ||
            StartupResult(player.get()) != AETHER_RUNTIME_PLAYING || !modifier("read") || !snapshot ||
            std::string_view(snapshot).find("\"inGame\"") == std::string_view::npos) {
            throw std::runtime_error("Modifier reporting did not follow the active VM.");
        }
        if (modifier("locks", "2147483648", "rance10") || modifier("locks", "1", "rance10") ||
            !modifier("close") || modifier("read") || snapshot) {
            throw std::runtime_error("Modifier accepted invalid locks or continued reporting after close.");
        }
        if (!modifier("open") || !snapshot) throw std::runtime_error("Could not reopen the active modifier.");
        aether_runtime_playback_close(player.get());
        if (modifier("open") || modifier("read") || snapshot) {
            throw std::runtime_error("Closed playback retained modifier access.");
        }
        aether::tests::system4::WriteLifecycleFixture(game, 0, false, false);

        const auto store = game / ".aether-mods";
        if (fs::exists(store)) throw std::runtime_error("A clean launch created a MOD store.");
        const auto script = game / "lifecycle.ain";
        fs::create_directories(store / "rollback");
        fs::rename(script, store / "rollback/lifecycle.ain");
        constexpr auto journal =
            R"({"previous":{"version":1,"mods":[],"base":{}},"files":{"lifecycle.ain":true}})";
        aether::tests::system4::WriteLifecycleFixture(game, 0, false, true);
        std::ofstream(store / "pending.json") << journal;
        if (!aether_runtime_playback_open(player.get(), path.c_str(), nullptr, storage.c_str(), argv[1]) ||
            StartupResult(player.get()) != AETHER_RUNTIME_FINISHED || fs::exists(store / "pending.json")) {
            throw std::runtime_error("The provider opened the interrupted script instead of the original.");
        }
        fs::create_directories(store / "rollback");
        fs::rename(script, store / "rollback/lifecycle.ain");
        std::ofstream(store / "pending.json") << journal;
        // The interrupted update removed the only AIN. The library identity
        // permits rollback, then the normal detector must select System 4 again.
        fs::create_directory(game / "nested");
        std::ofstream(game / "nested/selected.xp3") << "old selection";
        if (!aether_runtime_playback_open_library_game(player.get(), path.c_str(), "nested/selected.xp3", storage.c_str(),
                argv[1], nullptr, "xsystem4") || StartupResult(player.get()) != AETHER_RUNTIME_FINISHED ||
            !fs::is_regular_file(script) || fs::exists(store / "pending.json") || fs::exists(store / "rollback")) {
            throw std::runtime_error("The prior System 4 card did not recover its original executable script.");
        }
        std::ofstream(store / "pending.json") << "{invalid";
        if (aether_runtime_playback_open(player.get(), path.c_str(), nullptr, storage.c_str(), argv[1]) ||
            !fs::exists(store / "pending.json")) {
            throw std::runtime_error("A corrupt MOD journal must block provider startup.");
        }
        const char *error = aether_runtime_playback_error(player.get());
        if (!error || std::string_view(error).find("invalid_manifest") == std::string_view::npos) {
            throw std::runtime_error("MOD recovery failure lost its diagnostic.");
        }
        namespace routing = aether::native_host;
        const routing::LaunchCapabilities capabilities{{"xsystem4", "xsystem35"}, {"xsystem4", "xsystem35"}, {}, true};
        const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
        routing::LaunchRequest request;
        request.path = path;
        request.host = routing::HostPreference::Native;
        std::string failure;
        // Without the AIN the detector recognizes a different, non-MOD runtime.
        std::ofstream(game / "ADISK.DAT") << "System 3";
        std::ofstream(game / "ACG.DAT") << "System 3 graphics";
        fs::create_directories(store / "rollback");
        fs::rename(script, store / "rollback/lifecycle.ain");
        std::ofstream(store / "pending.json") << journal;
        if (routing::ResolvePlaybackLaunch(environment, request, failure).runtime != "system3" ||
            !failure.empty() || !fs::exists(store / "pending.json")) {
            throw std::runtime_error("An unrelated title consumed an AliceSoft MOD journal.");
        }
        request.previous_runtime = "xsystem4";
        if (routing::ResolvePlaybackLaunch(environment, request, failure).runtime != "xsystem4" ||
            !failure.empty() || !fs::is_regular_file(script)) {
            throw std::runtime_error("A known AliceSoft title lost recovery to provisional detection.");
        }
        // Removing the MOD's only AIN now restores a System 3.5 scenario.
        std::ofstream(game / "ADISK.ALD") << "scenario";
        std::ofstream(store / "pending.json")
            << R"({"previous":{"version":1,"mods":[],"base":{}},"files":{"lifecycle.ain":false}})";
        request.previous_runtime.clear();
        const auto route = routing::ResolvePlaybackLaunch(environment, request, failure);
        if (!failure.empty() || route.runtime != "xsystem35" || fs::exists(script)) {
            throw std::runtime_error("Recovered title did not update its playback route.");
        }
        std::cout << "XSYSTEM4_STARTUP_CONTRACT_OK\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
