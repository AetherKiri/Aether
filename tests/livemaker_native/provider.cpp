#include "aether/game_detection.h"
#include "aether/native_host/runtime_session.h"
#include "engine_runtime_provider.h"

#define SDL_MAIN_HANDLED
#include <SDL.h>
#include <algorithm>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <thread>
#include <vector>

namespace fs = std::filesystem;
using namespace aether::native_host;

namespace {
void Require(bool ok, const std::string &message) {
    if (!ok) throw std::runtime_error(message);
}

void Check(engine_handle_t handle, engine_result_t result) {
    if (result != ENGINE_RESULT_OK) {
        auto *error = handle ? engine_get_last_error(handle) : nullptr;
        throw std::runtime_error("Engine result " + std::to_string(result) + " " + (error ? error : ""));
    }
}

struct Workspace {
    fs::path root = fs::temp_directory_path() / ("aether-livemaker-" +
        std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    ~Workspace() { std::error_code error; fs::remove_all(root, error); }
};

void Play(const std::string &game, const std::string &saves, bool automatic) {
    RuntimeSession session;
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    desc.writable_path_utf8 = saves.c_str();
    desc.cache_path_utf8 = saves.c_str();
    Check(nullptr, session.Create(desc));
    const auto handle = session.handle();
    if (!automatic) {
        engine_option_t option{};
        option.key_utf8 = "runtime";
        option.value_utf8 = "livemaker";
        Check(handle, engine_set_option(handle, &option));
        // A plausible header can pass detection while the VF index is
        // unreadable. A retry on the same session must get a fresh device.
        auto broken = fs::u8path(game).parent_path() / "broken";
        fs::create_directory(broken);
        const char header[32] = {'v', 'f', 102, 0, 0, 0, 1};
        std::ofstream(broken / "game.dat", std::ios::binary).write(header, sizeof(header));
        const auto before = SDL_WasInit(SDL_INIT_AUDIO);
        Require(engine_open_game(handle, broken.u8string().c_str(), nullptr) == ENGINE_RESULT_IO_ERROR,
                "Malformed archive should fail during startup");
        Require(SDL_WasInit(SDL_INIT_AUDIO) == before, "Failed startup leaked SDL audio");
    }
    Check(handle, engine_open_game_async(handle, game.c_str(), nullptr));
    uint32_t state = ENGINE_STARTUP_STATE_RUNNING;
    for (int i = 0; i < 3000 && state == ENGINE_STARTUP_STATE_RUNNING; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        Check(handle, engine_get_startup_state(handle, &state));
    }
    Require(state == ENGINE_STARTUP_STATE_SUCCEEDED, std::string("Open failed: ") + engine_get_last_error(handle));
    Check(handle, engine_set_surface_size(handle, 1600, 900));
    for (int i = 0; i < 5; ++i) Check(handle, engine_tick(handle, 16));
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    Check(handle, engine_get_frame_desc(handle, &frame));
    Require(frame.width == 800 && frame.height == 600 && frame.stride_bytes == 3200 &&
            frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888 && frame.frame_serial > 0, "Invalid project frame");
    std::vector<uint8_t> pixels(frame.stride_bytes * frame.height);
    Check(handle, engine_read_frame_rgba(handle, pixels.data(), pixels.size()));
    // The loose startup script places a 16x8 image at (10,10). The script
    // embedded in game.exe does not. Check that the override was rendered.
    const auto offset = (10 * frame.width + 10) * 4;
    Require(pixels[offset] == 255 && pixels[offset + 1] == 0 && pixels[offset + 2] == 0 &&
            pixels[offset + 3] == 255 && pixels[offset - 4] == 0, "Missing loose image");
    Check(handle, engine_pause(handle));
    Check(handle, engine_resume(handle));
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.x = 10;
    event.y = 10;
    for (auto type : {ENGINE_INPUT_EVENT_POINTER_MOVE, ENGINE_INPUT_EVENT_POINTER_DOWN, ENGINE_INPUT_EVENT_POINTER_UP}) {
        event.type = type;
        Check(handle, engine_send_input(handle, &event));
        Check(handle, engine_tick(handle, 16));
    }
    Check(handle, session.Close());
}
}

int main(int argc, char **argv) {
    try {
        Require(argc == 2, "Pass the synthetic fixture directory");
        RegisterProviders();
        Require(SupportsRuntime("livemaker"), "LiveMaker provider missing");
        Workspace tmp;
        const auto root = tmp.root / "game", saves = tmp.root / "data", fixtures = fs::u8path(argv[1]);
        fs::create_directories(root);
        fs::create_directories(saves);
        for (const auto &file : fs::directory_iterator(fixtures / "render"))
            fs::copy_file(file.path(), root / file.path().filename());
        const std::string game = root.u8string();
        Require(engine_probe_runtime_provider("livemaker", game.c_str()) == 0, "Loose scripts alone matched");
        fs::copy_file(fixtures / "game.exe", root / "game.exe");
        Require(engine_probe_runtime_provider("livemaker", game.c_str()) >= 90, "Bound EXE not detected");
        Require(aether::game_detection::DetectGame(game).engine == "livemaker", "Incorrect runtime");
        Play(game, saves.u8string(), false);
        Play(game, saves.u8string(), true);
        Require(!fs::exists(root / "save.dat"), "Game directory was modified");
        int count = 0;
        for (const auto &file : fs::recursive_directory_iterator(saves))
            if (file.path().filename() == "save.dat" && file.file_size() > 0) ++count;
        Require(count == 1, "Expected one isolated status file after reopen");
    } catch (const std::exception &e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
