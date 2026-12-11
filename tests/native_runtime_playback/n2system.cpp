#include "aether/native_host/runtime_playback.h"

#include <array>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <thread>

namespace {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message && *message ? message : "N2System playback failed.");
}

void ExpectColor(aether_runtime_playback *player, const std::array<uint8_t, 3> &color) {
    const auto deadline = Clock::now() + 20s;
    do {
        const auto state = aether_runtime_playback_tick(player);
        Require(state == AETHER_RUNTIME_OPENING || state == AETHER_RUNTIME_PLAYING,
                aether_runtime_playback_error(player));
        engine_frame_desc_t frame{};
        const auto *pixels = aether_runtime_playback_read_frame(player, nullptr, &frame);
        if (pixels) {
            Require(frame.width == 320 && frame.height == 180 && frame.stride_bytes >= 4 * frame.width,
                    "Expected a 320x180 N2System RGBA frame.");
            const auto *center = pixels + frame.stride_bytes * 90 + 4 * 160;
            if (center[0] == color[0] && center[1] == color[1] && center[2] == color[2]) return;
        }
        std::this_thread::sleep_for(16ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("N2System did not publish the expected color.");
}

void PressEnter(aether_runtime_playback *player) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.key_code = 13;
    event.type = ENGINE_INPUT_EVENT_KEY_DOWN;
    aether_runtime_playback_input(player, &event);
    aether_runtime_playback_tick(player);
    event.type = ENGINE_INPUT_EVENT_KEY_UP;
    aether_runtime_playback_input(player, &event);
}

fs::path FindSlot(const fs::path &game) {
    const auto bank = game / "savedata/AetherN2System";
    if (!fs::is_directory(bank)) return {};
    for (const auto &profile : fs::directory_iterator(bank)) {
        const auto slot = profile.path() / "0001/0001.sav";
        if (fs::is_regular_file(slot)) return slot;
    }
    return {};
}

void RequireSlot(const fs::path &game) {
    const auto slot = FindSlot(game);
    Require(!slot.empty(), "N2System did not write a game-local slot.");
    std::array<char, 8> magic{};
    std::ifstream file(slot, std::ios::binary);
    Require(bool(file.read(magic.data(), magic.size())) &&
                std::string_view(magic.data(), magic.size()) == "AN2SSAV1",
            "Unexpected N2System save signature.");
}
} // namespace

int wmain(int argc, wchar_t **argv) {
    if (argc != 5) {
        std::cerr << "Usage: aether-n2system-playback-contract write|restore|off SCRATCH FIXTURE FONT\n";
        return 2;
    }
    const std::wstring_view action(argv[1]);
    if (action != L"write" && action != L"restore" && action != L"off") return 2;
    const fs::path scratch(argv[2]);
    const fs::path fixture(argv[3]);
    const auto game = scratch / L"N2System \u4e2d\u6587";
    const auto support = scratch / L"Support \u4e2d\u6587";
    try {
        if (action != L"restore") {
            fs::create_directories(game / "nss");
            fs::create_directories(support);
            fs::copy_file(fixture / "aether-n2system.json", game / "aether-n2system.json");
            fs::copy_file(fixture / "nss/persistent.nss", game / "nss/boot.nss");
        } else {
            RequireSlot(game);
        }
        std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player{
            aether_runtime_playback_create(), aether_runtime_playback_destroy};
        Require(player != nullptr, "Could not allocate the N2System playback session.");
        // A direct open in a fresh OS process exercises the production route.
        const bool opened = aether_runtime_playback_open(
            player.get(), game.u8string().c_str(), nullptr, support.u8string().c_str(),
            fs::path(argv[4]).u8string().c_str());
        aether_runtime_launch_info route{};
        Require(aether_runtime_playback_launch_info(player.get(), &route) &&
                    std::string_view(route.runtime) == "n2system",
                "The shared detector must recognize the N2System fixture.");
        if (action == L"off") {
            Require(!opened && std::string_view(route.reason) == "provider_missing",
                    "The opt-out build must report that the N2System provider is unavailable.");
            std::cout << "N2System detection works with its provider disabled.\n";
            return 0;
        }
        Require(opened, aether_runtime_playback_error(player.get()));
        Require(std::string_view(route.host) == "native", "N2System must use the native playback host.");
        if (action == L"write") {
            ExpectColor(player.get(), {0, 0, 255});
            Require(aether_runtime_playback_set_paused(player.get(), true), "Could not pause N2System.");
            PressEnter(player.get());
            ExpectColor(player.get(), {0, 0, 255});
            Require(FindSlot(game).empty(), "Paused input advanced the script.");
            Require(aether_runtime_playback_set_paused(player.get(), false), "Could not resume N2System.");
            PressEnter(player.get());
            ExpectColor(player.get(), {255, 0, 0});
            RequireSlot(game);
            std::cout << "N2System rendered blue and red and wrote its game-local slot.\n";
        } else {
            ExpectColor(player.get(), {255, 0, 0});
            PressEnter(player.get());
            ExpectColor(player.get(), {0, 128, 0});
            std::cout << "N2System restored the red frame in a fresh process and advanced to green.\n";
        }
        aether_runtime_playback_close(player.get());
        Require(aether_runtime_playback_tick(player.get()) == AETHER_RUNTIME_IDLE, "Could not close N2System.");
        return 0;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
