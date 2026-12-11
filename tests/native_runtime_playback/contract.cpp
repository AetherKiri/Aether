#include "aether/native_host/runtime_playback.h"
#if defined(__APPLE__)
#include "aether/native_host/apple_game_text.h"
#endif

#include <chrono>
#include <filesystem>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <thread>

namespace {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

struct Scratch {
    const fs::path path = fs::temp_directory_path() /
        ("aether-runtime-playback-" + std::to_string(Clock::now().time_since_epoch().count()));
    Scratch() { fs::create_directory(path); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(path, error);
    }
};

void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message ? message : "Native playback failed.");
}

void ExpectFrame(aether_runtime_playback *player, uint8_t green_and_blue) {
    const auto deadline = Clock::now() + 5s;
    do {
        const auto state = aether_runtime_playback_tick(player);
        Require(state != AETHER_RUNTIME_FAILED, aether_runtime_playback_error(player));
        engine_frame_desc_t frame{};
        const uint8_t *pixels = aether_runtime_playback_read_frame(player, nullptr, &frame);
        if (pixels) {
            Require(frame.width == 640 && frame.height == 480, "Expected a 640x480 ONS frame.");
            const uint8_t *center = pixels + frame.stride_bytes * (frame.height / 2) + 4 * (frame.width / 2);
            if (center[0] == 255 && center[1] == green_and_blue && center[2] == green_and_blue) {
                return;
            }
        }
        std::this_thread::sleep_for(15ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("The expected ONS frame was never published.");
}

void PressEnter(aether_runtime_playback *player) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.key_code = 13;
    event.type = ENGINE_INPUT_EVENT_KEY_DOWN;
    aether_runtime_playback_input(player, &event);
    event.type = ENGINE_INPUT_EVENT_KEY_UP;
    aether_runtime_playback_input(player, &event);
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 3) {
        std::cerr << "Usage: aether-runtime-playback-contract SCRIPT FONT\n";
        return 2;
    }
    try {
        Scratch scratch;
        auto game = scratch.path / "game";
#if !defined(_WIN32)
        // Exercise game and save paths longer than the original ONS path buffer.
        while (game.native().size() <= 256) {
            game /= "nested library and game resource directory";
        }
#endif
        fs::create_directories(game);
        fs::copy_file(argv[1], game / "0.txt");
        const auto save = game / "savedata" / "save1.dat";
        const auto game_path = game.u8string();
#if defined(__APPLE__)
        const auto encoding = aether::native_host::AppleGameText(game_path, "setGameEncoding", "UTF-8");
        Require(encoding.find("\"encoding\":\"UTF-8\"") != std::string::npos, "Could not set portable ONS encoding.");
        const auto font = aether::native_host::AppleGameText(
            game_path, "importGameFont", fs::canonical(fs::u8path(argv[2])).u8string());
        Require(font.find("\"fontAvailable\":true") != std::string::npos, "Could not import the portable ONS font.");
#endif
        const auto storage = (scratch.path / "support").u8string();
        std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player{
            aether_runtime_playback_create(), aether_runtime_playback_destroy};
        Require(player != nullptr, "Could not allocate the native player.");
        // Open directly on a cold process. No import or provider-list call has run.
        auto open = [&] {
            const bool opened = aether_runtime_playback_open(
                player.get(), game_path.c_str(), nullptr, storage.c_str(), argv[2]);
            Require(opened, aether_runtime_playback_error(player.get()));
        };
        open();
        ExpectFrame(player.get(), 255);
        Require(aether_runtime_playback_set_paused(player.get(), true), "Could not pause.");
        PressEnter(player.get());
        ExpectFrame(player.get(), 255);
        Require(!fs::exists(save), "Paused input advanced the game.");
        Require(aether_runtime_playback_set_paused(player.get(), false), "Could not resume.");
        PressEnter(player.get());
        ExpectFrame(player.get(), 0);
        Require(fs::file_size(save) > 0, "The game-local save is empty.");
        aether_runtime_playback_close(player.get());
        Require(aether_runtime_playback_tick(player.get()) == AETHER_RUNTIME_IDLE,
                "Closing should return to idle.");
        open();
        ExpectFrame(player.get(), 0);
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
