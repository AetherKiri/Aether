#include "aether/native_host/runtime_playback.h"

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <thread>

namespace fs = std::filesystem;
using namespace std::chrono_literals;

int main(int argc, char **argv) try {
    if (argc != 2 && argc != 3) throw std::runtime_error("Expected a primary font and optional symbol font.");
    struct Scratch {
        fs::path path = fs::temp_directory_path() / ("aether-kirikiri-font-" +
            std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        ~Scratch() { std::error_code ignored; fs::remove_all(path, ignored); }
    } scratch;
    const auto game = scratch.path / "game", storage = scratch.path / "user";
    fs::create_directories(game);
    fs::create_directory(storage);
    const auto primary = scratch.path / "default.otf";
    fs::create_symlink(fs::absolute(argv[1]), primary);
    if (argc == 3) {
        const auto directory = scratch.path / "font-fallbacks";
        fs::create_directory(directory);
        fs::create_symlink(fs::absolute(argv[2]), directory / "aetherkiri-runtime-symbols.ttf");
    }

    std::ofstream(game / "startup.tjs") << R"(
var window = new Window();
window.setInnerSize(64, 48);
var layer = new Layer(window, null);
layer.setImageSize(64, 48);
layer.setSizeToImageSize();
layer.colorRect(0, 0, 64, 48, 0x000000);
layer.font.face = "Noto Sans Symbols 2";
layer.font.height = 24;
layer.drawText(1, 0, "\x265c", 0xffffff, 255, true);
layer.drawText(33, 0, "\x0378", 0xffffff, 255, true);
layer.colorRect(0, 47, 64, 1, 0x00ff00);
layer.visible = true;
window.visible = true;
)";
    std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player(
        aether_runtime_playback_create(), aether_runtime_playback_destroy);
    if (!player || !aether_runtime_playback_open(player.get(), game.c_str(), nullptr, storage.c_str(), primary.c_str()))
        throw std::runtime_error("Could not open the symbol font fixture.");
    const auto deadline = std::chrono::steady_clock::now() + 5s;
    do {
        if (aether_runtime_playback_tick(player.get()) == AETHER_RUNTIME_FAILED)
            throw std::runtime_error(aether_runtime_playback_error(player.get()));
        engine_frame_desc_t frame{};
        frame.struct_size = sizeof(frame);
        const auto *pixels = aether_runtime_playback_read_frame(player.get(), nullptr, &frame);
        const auto *marker = pixels && frame.width == 64 && frame.height == 48
            ? pixels + 47 * frame.stride_bytes : nullptr;
        if (marker && marker[0] == 0 && marker[1] == 255 && marker[2] == 0) {
            unsigned rook = 0, missing = 0;
            for (unsigned y = 0; y < 40; ++y) {
                const auto *row = pixels + y * frame.stride_bytes;
                for (unsigned x = 0; x < 32; ++x) {
                    rook += row[x * 4] > 96;
                    missing += row[(32 + x) * 4] > 96;
                }
            }
            std::cout << "Chess rook pixels " << rook << ", unassigned character pixels " << missing << '\n';
            return (argc == 3 ? rook > 0 : rook == 0) && missing == 0 ? 0 : 1;
        }
        std::this_thread::sleep_for(10ms);
    } while (std::chrono::steady_clock::now() < deadline);
    throw std::runtime_error("Timed out waiting for the rendered symbol font fixture.");
} catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    return 1;
}
