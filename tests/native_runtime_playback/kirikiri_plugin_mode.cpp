#include "aether/native_host/runtime_playback.h"
#include "engine_options.h"
#include "engine_runtime_provider.h"

#include <atomic>
#include <chrono>
#include <cstdlib>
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

constexpr char environment_key[] = "AETHERKIRI_PLUGIN_LOAD_MODE";

struct Scratch {
    const fs::path root = fs::temp_directory_path() /
        ("aether-kirikiri-plugin-mode-" + std::to_string(Clock::now().time_since_epoch().count()));
    Scratch() { fs::create_directory(root); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message && *message ? message : "Native playback failed.");
}

void Open(aether_runtime_playback *player, const fs::path &game, const fs::path &storage, const char *font) {
    const bool opened = aether_runtime_playback_open(player, game.c_str(), nullptr, storage.c_str(), font);
    Require(opened, aether_runtime_playback_error(player));
}

void WaitForPlayback(aether_runtime_playback *player) {
    const auto deadline = Clock::now() + 5s;
    do {
        const auto state = aether_runtime_playback_tick(player);
        Require(state == AETHER_RUNTIME_OPENING || state == AETHER_RUNTIME_PLAYING,
                aether_runtime_playback_error(player));
        if (state == AETHER_RUNTIME_PLAYING) return;
        std::this_thread::sleep_for(10ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("Timed out opening playback.");
}

void CheckMode(aether_runtime_playback *player, const fs::path &game, const fs::path &storage,
               const char *font, bool full) {
    Open(player, game, storage, font);
    WaitForPlayback(player);
    const auto deadline = Clock::now() + 5s;
    do {
        engine_frame_desc_t frame{};
        frame.struct_size = sizeof(frame);
        if (const auto *pixels = aether_runtime_playback_read_frame(player, nullptr, &frame)) {
            Require(frame.width == 64 && frame.height == 48 && frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888,
                    "Expected a readable 64x48 plugin witness.");
            const auto *pixel = pixels + 4 * frame.stride_bytes + 4 * 4;
            if (pixel[1] == 255 || pixel[2] == 255) {
                Require((pixel[1] == 255) == full, full ? "SQLite was missing in Full mode."
                                                       : "SQLite was loaded in Core mode.");
                return;
            }
        }
        Require(aether_runtime_playback_tick(player) == AETHER_RUNTIME_PLAYING, aether_runtime_playback_error(player));
        std::this_thread::sleep_for(10ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("Timed out waiting for the SQLite registration witness.");
}

std::atomic<bool> mixed_provider_opened = false;
const engine_runtime_provider_v1_t mixed_provider = [] {
    engine_runtime_provider_v1_t provider{};
    provider.struct_size = sizeof(provider);
    provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    provider.runtime_id_utf8 = "test_plugin_mode";
    provider.display_name_utf8 = "Plugin-mode dispatch test";
    provider.probe = [](void *, const char *path) { return fs::exists(fs::path(path) / "provider.marker") ? 100 : 0; };
    provider.create = [](void *, const engine_runtime_host_v1_t *, const engine_create_desc_t *, void **runtime) {
        static int session;
        *runtime = &session;
        return ENGINE_RESULT_OK;
    };
    provider.destroy = [](void *) {};
    provider.open_game = [](void *, const char *, const char *) {
        mixed_provider_opened = true;
        return ENGINE_RESULT_OK;
    };
    provider.tick = [](void *, uint32_t) { return ENGINE_RESULT_OK; };
    provider.set_option = [](void *, const engine_option_t *option) {
        const std::string_view key(option->key_utf8);
        return key == ENGINE_OPTION_PLUGIN_LOAD_MODE || key == "font_dir"
            ? ENGINE_RESULT_INVALID_ARGUMENT : ENGINE_RESULT_NOT_SUPPORTED;
    };
    return provider;
}();

} // namespace

int main(int argc, char **argv) try {
    Require(argc == 2, "Expected the runtime font path.");
    const Scratch scratch;
    const auto game = scratch.root / "game";
    const auto storage = scratch.root / "storage";
    fs::create_directory(game);
    fs::create_directory(storage);
    std::ofstream(game / "startup.tjs") << R"(
var window = new Window();
window.setInnerSize(64, 48);
var layer = new Layer(window, null);
layer.setImageSize(64, 48);
layer.setSizeToImageSize();
layer.colorRect(0, 0, 64, 48, typeof global.Sqlite == "undefined" ? 0x0000ff : 0x00ff00);
layer.visible = true;
window.visible = true;
)";

    std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player(
        aether_runtime_playback_create(), aether_runtime_playback_destroy);
    Require(player != nullptr, "Could not create native playback.");
    const auto select = [&](const char *mode) {
        aether_runtime_playback_set_kirikiri_plugin_load_mode(player.get(), mode);
    };
    const auto check = [&](bool full) { CheckMode(player.get(), game, storage, argv[1], full); };

    unsetenv(environment_key);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    check(true);
    check(false);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    select(nullptr);
    check(false);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    select("invalid");
    check(false);

    setenv(environment_key, ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL, 1);
    select(ENGINE_PLUGIN_LOAD_MODE_KRKRSDL3);
    check(true);
    setenv(environment_key, ENGINE_PLUGIN_LOAD_MODE_KRKRSDL3, 1);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    check(false);
    setenv(environment_key, " " ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL " ", 1);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    check(false);
    setenv(environment_key, "", 1);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    check(true);
    unsetenv(environment_key);
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    aether_runtime_playback_close(player.get());
    check(false);

    Require(engine_register_runtime_provider(&mixed_provider) == ENGINE_RESULT_OK,
            "Could not register the mixed-entry provider.");
    std::ofstream(game / "provider.marker") << "Claim this KiriKiri-labelled entry through automatic dispatch.\n";
    select(ENGINE_PLUGIN_LOAD_MODE_AETHER_ALL);
    Open(player.get(), game, storage, argv[1]);
    WaitForPlayback(player.get());
    aether_runtime_launch_info route{};
    Require(aether_runtime_playback_launch_info(player.get(), &route) && std::string_view(route.runtime) == "kirikiri",
            "Expected the mixed entry to retain its KiriKiri label.");
    Require(mixed_provider_opened, "Expected automatic dispatch to open the mixed entry through the test provider.");
    return 0;
} catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    return 1;
}
