#include "aether/native_host/runtime_playback.h"
#include "fixture.h"

#include <chrono>
#include <filesystem>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>

namespace fs = std::filesystem;
using namespace std::chrono_literals;

namespace {

void Check(bool ok, const char *message) {
    if (!ok) throw std::runtime_error(message);
}

class Playback {
public:
    void Open(const fs::path &game, const fs::path &storage, const fs::path &font,
              const char *selected) {
        Check(player_ != nullptr, "create RFVP playback");
        Ensure(aether_runtime_playback_open(player_.get(), game.u8string().c_str(), selected,
                  storage.u8string().c_str(), font.u8string().c_str()), "open RFVP");
        aether_runtime_launch_info route{};
        Check(aether_runtime_playback_launch_info(player_.get(), &route) &&
                  std::string_view(route.runtime) == "rfvp" &&
                  std::string_view(route.host) == "native",
              "RFVP routed to the standalone provider");
        const auto deadline = std::chrono::steady_clock::now() + 10s;
        aether_runtime_playback_state state;
        do {
            state = Tick();
            if (state == AETHER_RUNTIME_PLAYING) return;
            Ensure(state == AETHER_RUNTIME_OPENING, "start RFVP");
        } while (std::chrono::steady_clock::now() < deadline);
        Ensure(false, "RFVP startup timed out");
    }

    void Close() {
        aether_runtime_playback_close(player_.get());
        Check(aether_runtime_playback_tick(player_.get()) == AETHER_RUNTIME_IDLE, "RFVP closed");
    }

    void ExpectPixel(uint8_t color) {
        const auto deadline = std::chrono::steady_clock::now() + 6s;
        do {
            Step();
            engine_frame_desc_t frame{};
            const auto *pixels = aether_runtime_playback_read_frame(player_.get(), nullptr, &frame);
            if (!pixels) continue;
            Check(frame.width == 1024 && frame.height == 640 && frame.stride_bytes >= 4096,
                  "RFVP 1024x640 RGBA layout");
            const auto *pixel = pixels + 200 * frame.stride_bytes + 200 * 4;
            if (pixel[0] == color && pixel[1] == color && pixel[2] == color && pixel[3] == 255) {
                return;
            }
        } while (std::chrono::steady_clock::now() < deadline);
        throw std::runtime_error("RFVP did not render the expected pixel " + std::to_string(color));
    }

    void Click() {
        Send(ENGINE_INPUT_EVENT_POINTER_DOWN);
        Send(ENGINE_INPUT_EVENT_POINTER_UP);
    }

    void Key(int key) {
        Send(ENGINE_INPUT_EVENT_KEY_DOWN, key);
        Send(ENGINE_INPUT_EVENT_KEY_UP, key);
    }

    void Pause() {
        engine_frame_desc_t before{};
        Check(aether_runtime_playback_read_frame(player_.get(), nullptr, &before) != nullptr,
              "RFVP frame before pause");
        Ensure(aether_runtime_playback_set_paused(player_.get(), true), "pause RFVP");
        Click();
        engine_frame_desc_t after{};
        Check(!aether_runtime_playback_read_frame(player_.get(), &before.frame_serial, &after),
              "RFVP keeps its frame serial while paused");
        Ensure(aether_runtime_playback_set_paused(player_.get(), false), "resume RFVP");
    }

private:
    void Ensure(bool ok, const char *message) {
        if (ok) return;
        const char *error = aether_runtime_playback_error(player_.get());
        throw std::runtime_error(std::string(message) + (error && *error ? std::string(": ") + error : ""));
    }

    aether_runtime_playback_state Tick() {
        std::this_thread::sleep_for(17ms);
        return aether_runtime_playback_tick(player_.get());
    }

    void Step() {
        Ensure(Tick() == AETHER_RUNTIME_PLAYING, "tick RFVP");
    }

    void Send(uint32_t type, int key = 0) {
        engine_input_event_t event{};
        event.struct_size = sizeof(event);
        event.type = type;
        event.x = event.y = 200;
        event.key_code = key;
        aether_runtime_playback_input(player_.get(), &event);
        Step();
        Step();
    }

    std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)>
        player_{aether_runtime_playback_create(), aether_runtime_playback_destroy};
};

} // namespace

#if defined(_WIN32)
int wmain(int argc, wchar_t **argv) {
#else
int main(int argc, char **argv) {
#endif
    if (argc != 4) {
        std::cerr << "usage: aether-rfvp-playback-contract write|restore SCRATCH FONT\n";
        return 2;
    }
    const fs::path action(argv[1]);
    if (action != "write" && action != "restore") return 2;
    const bool restore = action == "restore";
    const fs::path scratch(argv[2]);
    const auto game = scratch / fs::u8path(u8"RFVP \u4e2d\u6587");
    const auto storage = scratch / fs::u8path(u8"App \u4e2d\u6587");
    const auto scenario = game / "input.hcb";
    const auto slot = game / "savedata/rfvp/03039d9aee24b3a8/save/rfvp_s000.bin";
    try {
        if (!restore) {
            fs::create_directories(game);
            fs::create_directories(storage);
            Check(!fs::exists(slot), "write fixture requires a fresh scratch directory");
            write_input_fixture(scenario);
        }
        Playback playback;
        playback.Open(game, storage, argv[3], restore ? "input.hcb" : nullptr);
        playback.ExpectPixel(255);
        if (restore) {
            playback.Key(120); // F9
            playback.ExpectPixel(0);
            std::cout << "RFVP selected-HCB cold process: white RGBA, F9 restored black tile\n";
        } else {
            playback.Pause();
            playback.ExpectPixel(255);
            playback.Click();
            playback.ExpectPixel(0);
            playback.Key(116); // F5
            Check(fs::is_regular_file(slot) && fs::file_size(slot) > 16000, "F5 game-local save");
            std::cout << "RFVP folder: white RGBA, pause, pointer painted black, F5 game-local save\n";
        }
        playback.Close();
        return 0;
    } catch (const std::exception &error) {
        std::cerr << "RFVP contract: " << error.what() << '\n';
        return 1;
    }
}
