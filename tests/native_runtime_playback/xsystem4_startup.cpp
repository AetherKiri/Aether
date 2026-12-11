#include "aether/native_host/runtime_playback.h"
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
        std::cout << "XSYSTEM4_STARTUP_CONTRACT_OK\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
