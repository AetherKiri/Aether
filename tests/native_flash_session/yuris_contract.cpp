#include "aether/native_host/yuris_flash_playback.h"
#include "aether/native_host/platform_requests.h"
#include "aether/native_host/runtime_session.h"

#include <array>
#include <cmath>
#include <filesystem>
#include <iostream>
#include <stdexcept>
#include <vector>

namespace fs = std::filesystem;
namespace host = aether::native_host;
using Color = std::array<uint8_t, 4>;

static void Check(bool valid, const std::string &message) {
    if (!valid) throw std::runtime_error(message);
}
static void OK(engine_handle_t engine, engine_result_t status) {
    Check(status == ENGINE_RESULT_OK, std::to_string(status) + " " + engine_get_last_error(engine));
}

int main(int argc, char **argv) try {
    Check(argc == 4, "probe <original fixture> <storage> <font>");
    const auto game = fs::canonical(argv[1]), storage = fs::absolute(argv[2]), font = fs::absolute(argv[3]);
    fs::create_directories(storage);
    host::RuntimeSession session;
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    desc.writable_path_utf8 = storage.c_str();
    desc.cache_path_utf8 = storage.c_str();
    OK(nullptr, session.Create(desc));
    auto engine = session.handle();
    const engine_option_t runtime{"runtime", "yuris"};
    OK(engine, engine_set_option(engine, &runtime));
    OK(engine, engine_open_game(engine, game.c_str(), nullptr));
    host::YurisFlashPlayback overlay(game, storage / "flash", "", font.u8string());
    constexpr Color background{23, 54, 84, 255}, red{232, 43, 52, 255}, amber{231, 175, 24, 255}, white{255, 255, 255, 255};
    bool first = false, paused = false, resumed = false, stopped = false, naturally_ended = false;
    bool yellow = false, audio = false, failed = false, second = false, failure_handled = false;
    bool saw_red = false, saw_second = false;
    uint64_t paused_revision = 0;
    for (unsigned i = 0; i < 180; ++i) {
        OK(engine, engine_tick(engine, 16));
        host::PlatformRequest request;
        while (host::PollPlatformRequest(engine, request)) {
            if (request.operation == "yuris.flash.play") {
                if (!overlay.Open(request.argument)) {
                    Check(request.argument.rfind("missing.swf", 0) == 0, "could not open original SWF");
                    failed = true;
                    OK(engine, engine_submit_platform_response(engine, "yuris.flash.ended",
                        "result=error&message=flash_playback_unavailable"));
                } else if (!first) {
                    first = true;
                } else {
                    second = true;
                }
            } else if (request.operation == "yuris.flash.pause") {
                overlay.SetPaused(request.argument);
                if (overlay.Paused()) {
                    paused = true;
                    paused_revision = overlay.Revision();
                } else {
                    resumed = true;
                }
            } else if (request.operation == "yuris.flash.stop") {
                stopped = true;
                overlay.Close();
            } else if (request.operation == "yuris.flash.ended") {
                naturally_ended = true;
                overlay.Close();
                OK(engine, engine_submit_platform_response(engine, "yuris.flash.ended", request.argument.c_str()));
            }
        }
        Check(overlay.Tick(16), "tick Ruffle in the runtime's frame loop");
        if (overlay.Paused()) Check(paused_revision == overlay.Revision(), "pause advanced Ruffle");
        if (auto *movie = overlay.Session(); movie && !overlay.Paused()) {
            std::array<float, 1470> pcm{};
            Check(aether_flash_session_audio(movie, pcm.data(), pcm.size() / 2), "read original soundtrack");
            for (const auto sample : pcm) audio |= std::abs(sample) > 0.001;
        }
        engine_frame_desc_t frame{};
        frame.struct_size = sizeof(frame);
        OK(engine, engine_get_frame_desc(engine, &frame));
        Check(frame.width == 320 && frame.height == 180, "original story dimensions");
        std::vector<uint8_t> pixels(frame.stride_bytes * frame.height);
        OK(engine, engine_read_frame_rgba(engine, pixels.data(), pixels.size()));
        overlay.Composite(pixels.data(), frame);
        const auto pixel = [&](unsigned x, unsigned y) {
            const auto *p = pixels.data() + y * frame.stride_bytes + x * 4;
            return Color{p[0], p[1], p[2], p[3]};
        };
        if (overlay.Session() && !second && pixel(79, 95) != white) {
            const auto clip = pixel(79, 95);
            Check((clip == red || clip == amber) && pixel(0, 36) == clip &&
                  pixel(80, 95) == background && pixel(0, 35) == background,
                  "scale and clip the SWF to the script's negative-x rectangle");
            yellow |= clip == amber;
            saw_red |= clip == red;
        } else if (overlay.Session() && second && pixel(180, 90) != white) {
            Check(pixel(179, 90) == background && pixel(180, 90) == red && pixel(259, 139) == red
                && pixel(260, 139) == background, "composite a second placement");
            saw_second = true;
        }
        if ((stopped && !second) || naturally_ended) {
            Check(!overlay.Session() && pixel(36, 60) == background && pixel(200, 100) == background,
                  "provider stop removes the SWF from the story frame");
        }
        if (failed && pixel(0, 0) == Color{42, 170, 55, 255}) {
            failure_handled = true;
            break;
        }
    }
    Check(first && paused && resumed && stopped && second && naturally_ended &&
          yellow && audio && failed && failure_handled && saw_red && saw_second, "missing frame, audio, or guest lifecycle evidence");
    std::cout << "Original SWF composited and clipped, animated after pause, supplied audio, "
                 "stopped explicitly and naturally, then returned a working guest failure receipt.\n";
    return 0;
} catch (const std::exception &error) {
    std::cerr << error.what() << '\n';
    return 1;
}
