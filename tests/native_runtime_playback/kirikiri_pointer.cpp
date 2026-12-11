#include "aether/native_host/runtime_playback.h"
#include "engine_options.h"

#include <array>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <thread>
#include <type_traits>
#include <vector>

namespace {
namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;
using Pixel = std::array<uint8_t, 3>;

struct Scratch {
    const fs::path root = fs::temp_directory_path() /
        ("aether-kirikiri-pointer-" + std::to_string(Clock::now().time_since_epoch().count()));
    Scratch() { fs::create_directory(root); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message && *message ? message : "Native playback failed.");
}

fs::path CreateGame(const fs::path &root, const char *mode, const fs::path &script) {
    const auto game = root / mode;
    fs::create_directory(game);
    fs::copy_file(script, game / "startup.tjs");
    std::ofstream config(game / "aether_config.json");
    config << "{\"rendering\":{\"output_resolution\":\"" << mode << "\"}}";
    return game;
}

template <class Read>
void ExpectFrame(Read read, Pixel window, Pixel layer) {
    const auto deadline = Clock::now() + 10s;
    do {
        engine_frame_desc_t frame{};
        frame.struct_size = sizeof(frame);
        if (const auto *pixels = read(frame)) {
            Require(frame.width == 640 && frame.height == 480, "Expected the 640x480 source frame.");
            Require(frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888 && frame.stride_bytes >= 640 * 4,
                    "Expected a readable RGBA frame.");
            const auto color = [&](size_t x, size_t y) {
                const auto *pixel = pixels + y * frame.stride_bytes + x * 4;
                return Pixel{pixel[0], pixel[1], pixel[2]};
            };
            if (color(88, 40) == window && color(168, 40) == layer) return;
        }
        std::this_thread::sleep_for(10ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("Timed out waiting for the window and layer input witnesses.");
}

template <class Send>
void Click(float x, float y, Send send) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.x = x;
    event.y = y;
    for (auto type : {ENGINE_INPUT_EVENT_POINTER_MOVE, ENGINE_INPUT_EVENT_POINTER_DOWN, ENGINE_INPUT_EVENT_POINTER_UP}) {
        event.type = type;
        send(event);
    }
}

void CheckStandalone(aether_runtime_playback *player, const fs::path &game, const fs::path &cache,
                     const char *font, aether_frame_output_size target) {
    const bool opened = aether_runtime_playback_open(player, game.c_str(), nullptr, cache.c_str(), font);
    Require(opened, aether_runtime_playback_error(player));
    const auto read = [&](engine_frame_desc_t &frame) -> const uint8_t * {
        const auto state = aether_runtime_playback_tick(player);
        Require(state == AETHER_RUNTIME_OPENING || state == AETHER_RUNTIME_PLAYING,
                aether_runtime_playback_error(player));
        return aether_runtime_playback_read_frame(player, nullptr, &frame);
    };
    ExpectFrame(read, {0, 0, 255}, {0, 0, 255});
    const auto output = aether_runtime_playback_output_size(player, {640, 480});
    Require(output.width == target.width && output.height == target.height,
            "The resolution preset did not use a separate output size.");
    Click(392, 286, [&](const engine_input_event_t &event) {
        aether_runtime_playback_input(player, &event);
        Require(aether_runtime_playback_tick(player) == AETHER_RUNTIME_PLAYING, aether_runtime_playback_error(player));
    });
    ExpectFrame(read, {0, 255, 0}, {0, 255, 0});
    aether_runtime_playback_close(player);
}

void CheckLegacy(const fs::path &game, const fs::path &cache) {
    const auto cache_name = cache.string();
    const auto game_name = game.string();
    engine_create_desc_t create{};
    create.struct_size = sizeof(create);
    create.api_version = ENGINE_API_VERSION;
    create.writable_path_utf8 = game_name.c_str();
    create.cache_path_utf8 = cache_name.c_str();
    engine_handle_t handle = nullptr;
    Require(engine_create(&create, &handle) == ENGINE_RESULT_OK, "Could not create a legacy engine.");
    const auto destroy = [](engine_handle_t engine) { engine_destroy(engine); };
    std::unique_ptr<std::remove_pointer_t<engine_handle_t>, decltype(destroy)> engine(handle, destroy);
    const auto option = [&](const char *key, const char *value) {
        engine_option_t setting{};
        setting.key_utf8 = key;
        setting.value_utf8 = value;
        const auto result = engine_set_option(handle, &setting);
        Require(result == ENGINE_RESULT_OK, "Legacy setup option failed.");
    };
    option("runtime", "kirikiri");
    option(ENGINE_OPTION_RENDERER, ENGINE_RENDERER_DEBUG_CPU);
    // Godot can publish raw frames while accepting surface-space events.
    option(ENGINE_OPTION_FRAME_OUTPUT, ENGINE_FRAME_OUTPUT_RAW_SOURCE);
    Require(engine_set_surface_size(handle, 1280, 720) == ENGINE_RESULT_OK, "Could not set the legacy surface.");
    Require(engine_open_game(handle, game_name.c_str(), nullptr) == ENGINE_RESULT_OK,
            "Could not open the legacy game.");
    std::vector<uint8_t> pixels;
    const auto read = [&](engine_frame_desc_t &frame) -> const uint8_t * {
        Require(engine_tick(handle, 1.0 / 60.0) == ENGINE_RESULT_OK, "Legacy tick failed.");
        if (engine_get_frame_desc(handle, &frame) != ENGINE_RESULT_OK || !frame.width || !frame.height) return nullptr;
        pixels.resize(static_cast<size_t>(frame.stride_bytes) * frame.height);
        const auto result = engine_read_frame_rgba(handle, pixels.data(), pixels.size());
        return result == ENGINE_RESULT_OK ? pixels.data() : nullptr;
    };
    ExpectFrame(read, {0, 0, 255}, {0, 0, 255});
    Click(748, 429, [&](const engine_input_event_t &event) {
        Require(engine_send_input(handle, &event) == ENGINE_RESULT_OK, "Legacy input failed.");
        Require(engine_tick(handle, 1.0 / 60.0) == ENGINE_RESULT_OK, "Legacy tick failed after input.");
    });
    ExpectFrame(read, {255, 255, 0}, {0, 255, 0});
}

} // namespace

int main(int argc, char **argv) {
    if (argc != 3) {
        std::cerr << "Usage: aether-kirikiri-pointer-contract STARTUP FONT\n";
        return 2;
    }
    try {
        Scratch scratch;
        const auto original = CreateGame(scratch.root, "original", argv[1]);
        const auto hd = CreateGame(scratch.root, "1080p", argv[1]);
        std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player{
            aether_runtime_playback_create(), aether_runtime_playback_destroy};
        Require(player != nullptr, "Could not allocate playback.");
        const auto cache = scratch.root / "cache";
        CheckStandalone(player.get(), original, cache, argv[2], {640, 480});
        CheckStandalone(player.get(), hd, cache, argv[2], {1440, 1080});
        CheckLegacy(original, cache);
        std::cout << "KiriKiri source-space input passed at Original and 1080p. Legacy surface-space input passed.\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
