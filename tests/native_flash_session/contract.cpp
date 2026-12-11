#include "aether/native_host/flash_session.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <filesystem>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <vector>

namespace {
namespace fs = std::filesystem;

void require(bool result, const char *message)
{
    if (!result) throw std::runtime_error(message);
}

void open(aether_flash_session *session, const fs::path &movie, const fs::path &bank)
{
    if (!aether_flash_session_open(session, movie.u8string().c_str(), bank.u8string().c_str(), nullptr, nullptr)) {
        const auto *error = aether_flash_session_error(session);
        throw std::runtime_error(error ? error : "Flash could not open the fixture");
    }
}

void exercise(const fs::path &fixtures, const fs::path &bank)
{
    std::unique_ptr<aether_flash_session, decltype(&aether_flash_session_destroy)> session(
        aether_flash_session_create(), aether_flash_session_destroy);
    require(static_cast<bool>(session), "Create the Flash session");
    auto *player = session.get();
    aether_flash_frame frame{};
    require(aether_flash_session_frame(player, &frame) == nullptr, "Do not expose a frame before opening");
    require(!aether_flash_session_open(player, (bank / "missing.swf").u8string().c_str(),
        bank.u8string().c_str(), nullptr, nullptr) && aether_flash_session_error(player),
        "Report a missing SWF");

    open(player, fixtures / "from_shumway/timeline/timeline_loop/test.swf", bank);
    const auto *pixels = aether_flash_session_frame(player, &frame);
    require(pixels && frame.width > 0 && frame.height > 0 && frame.stride_bytes == frame.width * 4,
            "Deliver the initial RGBA frame");
    const size_t capacity = static_cast<size_t>(frame.stride_bytes) * frame.height;
    const std::vector<uint8_t> first(pixels, pixels + capacity);
    const auto serial = frame.serial;
    bool changed = false;
    for (int index = 0; index < 20; ++index) {
        require(aether_flash_session_tick(player, 1000.0 / 60.0), "Advance Ruffle frames");
        pixels = aether_flash_session_frame(player, &frame);
        require(pixels != nullptr, "Publish a frame after each tick");
        changed |= !std::equal(first.begin(), first.end(), pixels, pixels + capacity);
    }
    require(changed && frame.serial > serial, "Display the animated sequence");
    std::array<float, 735 * 2> samples{};
    require(aether_flash_session_audio(player, samples.data(), samples.size() / 2), "Read the stereo mixer");
    const auto paused_frame = frame.serial;
    aether_flash_session_set_paused(player, true);
    require(aether_flash_session_tick(player, 100) && aether_flash_session_frame(player, &frame) &&
            frame.serial == paused_frame, "Retain the current frame while paused");
    require(!aether_flash_session_audio(player, samples.data(), samples.size() / 2) &&
            !aether_flash_session_input(player, AETHER_FLASH_KEY_DOWN, 0, 0, 13, 0),
            "Suppress host input and audio while paused");
    aether_flash_session_set_paused(player, false);

    open(player, fixtures / "avm1/button_goto/test.swf", bank);
    require(aether_flash_session_input(player, AETHER_FLASH_POINTER_MOVE, 160, 160, 0, 0) &&
            aether_flash_session_input(player, AETHER_FLASH_POINTER_DOWN, 160, 160, 0, 0) &&
            aether_flash_session_tick(player, 33) &&
            aether_flash_session_input(player, AETHER_FLASH_POINTER_UP, 160, 160, 0, 0),
            "Forward pointer events in frame coordinates");
    open(player, fixtures / "avm1/shared_object/test.swf", bank);
    require(aether_flash_session_tick(player, 100), "Run the SharedObject fixture");
    session.reset();
    for (const auto &entry : fs::recursive_directory_iterator(bank)) {
        if (entry.path().filename() == "object.sol" && entry.is_regular_file() && entry.file_size() > 0) return;
    }
    throw std::runtime_error("Flush a SharedObject to the caller's save bank when closing");
}
} // namespace

int main(int argc, char **argv)
{
    const auto bank = fs::temp_directory_path() /
        ("aether-flash-session-" + std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
    int result = 0;
    try {
        require(argc == 2, "Pass the pinned Ruffle SWF fixture directory");
        exercise(fs::u8path(argv[1]), bank);
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        result = 1;
    }
    std::error_code cleanup;
    fs::remove_all(bank, cleanup);
    return result;
}
