#include "aether/native_host/runtime_playback.h"

#include <chrono>
#include <filesystem>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string_view>
#include <thread>

namespace {

namespace fs = std::filesystem;
using Clock = std::chrono::steady_clock;
using namespace std::chrono_literals;

struct Scratch {
    const fs::path path = fs::temp_directory_path() /
        ("aether-kirikiri-text-input-" + std::to_string(Clock::now().time_since_epoch().count()));
    Scratch() { fs::create_directory(path); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(path, error);
    }
};

void Require(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message && *message ? message : "Native playback failed.");
}

aether_runtime_text_input_state Snapshot(aether_runtime_playback *player) {
    aether_runtime_text_input_state result{};
    Require(aether_runtime_playback_get_text_input(player, &result), "Text input state unavailable.");
    return result;
}

void ExpectText(aether_runtime_text_input_state state, std::string_view text, int32_t anchor, int32_t caret) {
    if (!state.can_edit || !state.text_utf8 || std::string_view(state.text_utf8, state.text_utf8_bytes) != text ||
        state.selection_start != anchor || state.selection_end != caret) {
        std::cerr << "Editor state has attention " << state.attention_point_valid << ", can edit " << state.can_edit
                  << ", text '" << (state.text_utf8 ? state.text_utf8 : "") << "', selection "
                  << state.selection_start << ',' << state.selection_end << '\n';
        throw std::runtime_error("Unexpected KAG text or selection.");
    }
}

bool Edit(aether_runtime_playback *player, uint64_t revision, int32_t start, int32_t end,
          std::string_view text, int32_t anchor, int32_t caret) {
    const aether_runtime_text_edit edit{revision, start, end, text.data(), text.size(), anchor, caret};
    return aether_runtime_playback_edit_text(player, &edit);
}

void Key(aether_runtime_playback *player, int key) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = ENGINE_INPUT_EVENT_KEY_DOWN;
    event.key_code = key;
    aether_runtime_playback_input(player, &event);
    event.type = ENGINE_INPUT_EVENT_KEY_UP;
    aether_runtime_playback_input(player, &event);
}

void TickUntilPlaying(aether_runtime_playback *player) {
    const auto deadline = Clock::now() + 15s;
    do {
        const auto state = aether_runtime_playback_tick(player);
        if (state == AETHER_RUNTIME_PLAYING) return;
        Require(state == AETHER_RUNTIME_OPENING, aether_runtime_playback_error(player));
        std::this_thread::sleep_for(15ms);
    } while (Clock::now() < deadline);
    throw std::runtime_error("KiriKiri startup timed out.");
}

} // namespace

int main(int argc, char **argv) {
    if (argc != 4) {
        std::cerr << "Usage: aether-kirikiri-text-input-contract STARTUP KAG_SYSTEM_DIR FONT\n";
        return 2;
    }
    try {
        Scratch scratch;
        const auto game = scratch.path / "game";
        fs::create_directory(game);
        fs::copy_file(argv[1], game / "startup.tjs");
        for (const char *name : {"KAGLayer.tjs", "EditLayer.tjs"}) {
            fs::copy_file(fs::path(argv[2]) / name, game / name);
        }
        std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player{
            aether_runtime_playback_create(), aether_runtime_playback_destroy};
        Require(player != nullptr, "Could not allocate playback.");
        Require(aether_runtime_playback_open(player.get(), game.c_str(), nullptr,
                                             (scratch.path / "cache").c_str(), argv[3]),
                aether_runtime_playback_error(player.get()));
        TickUntilPlaying(player.get());

        const auto initial = Snapshot(player.get());
        Require(initial.ime_active && initial.attention_point_valid, "KAG failed to publish IME focus.");
        ExpectText(initial, u8"A😀漢Z", 4, 1);
        Require(Snapshot(player.get()).revision == initial.revision, "Identical snapshot changed revision.");

        Require(!Edit(player.get(), initial.revision, 2, 3, "x", 3, 3), "Edit split a surrogate pair.");
        Require(!Edit(player.get(), initial.revision, 1, 3, "\xc0\x80", 1, 1), "Accepted invalid UTF-8.");
        Require(!Edit(player.get(), initial.revision, 1, 3, "x", 2, 2), "Bypassed the script's onKeyPress filter.");
        ExpectText(Snapshot(player.get()), u8"A😀漢Z", 4, 1);
        Key(player.get(), 116); // VK_F5 toggles the script's deletion filter.
        TickUntilPlaying(player.get());
        Require(!Edit(player.get(), initial.revision, 1, 3, "", 1, 1), "Bypassed the script's onKeyDown filter.");
        ExpectText(Snapshot(player.get()), u8"A😀漢Z", 4, 1);
        Key(player.get(), 116);
        TickUntilPlaying(player.get());
        Require(Edit(player.get(), initial.revision, 0, 0, "", 3, 1), "Could not change selection.");
        auto current = Snapshot(player.get());
        ExpectText(current, u8"A😀漢Z", 3, 1);
        Require(!Edit(player.get(), initial.revision, 1, 3, "", 1, 1), "Accepted stale selection.");

        Require(Edit(player.get(), current.revision, 1, 3, "", 1, 1), "Could not delete selected emoji.");
        current = Snapshot(player.get());
        ExpectText(current, u8"A漢Z", 1, 1);
        Require(Edit(player.get(), current.revision, 1, 1, u8"日本😀", 5, 5), "Could not insert composed text.");
        current = Snapshot(player.get());
        ExpectText(current, u8"A日本漢Z", 3, 3);
        Require(Edit(player.get(), current.revision, 1, 3, u8"😀", 4, 1), "Could not replace the middle of the field.");
        current = Snapshot(player.get());
        ExpectText(current, u8"A😀漢Z", 4, 1);

        Key(player.get(), 113); // VK_F2 switches to a second editor with identical text and selection.
        Require(!Edit(player.get(), current.revision, 1, 3, "x", 2, 2), "Edit overtook queued input.");
        TickUntilPlaying(player.get());
        const auto other = Snapshot(player.get());
        ExpectText(other, u8"A😀漢Z", 4, 1);
        Require(other.revision > current.revision, "Editor switch reused the first revision.");
        Require(!Edit(player.get(), current.revision, 1, 3, "x", 2, 2), "Edit leaked to another editor.");

        Require(aether_runtime_playback_set_paused(player.get(), true), "Could not pause playback.");
        aether_runtime_text_input_state paused{};
        Require(!aether_runtime_playback_get_text_input(player.get(), &paused), "Paused editor remained active.");
        Require(aether_runtime_playback_set_paused(player.get(), false), "Could not resume playback.");
        Require(Snapshot(player.get()).revision > other.revision, "Pause reused the editor revision.");

        Key(player.get(), 115); // VK_F4 switches to a layer that only handles ordinary committed keys.
        TickUntilPlaying(player.get());
        const auto direct = Snapshot(player.get());
        Require(direct.attention_point_valid && !direct.ime_active && !direct.text_available && !direct.can_edit,
                "Direct editor has incorrect attention or editing capability.");
        Require(Edit(player.get(), direct.revision, -1, -1, u8"字😀", -1, -1), "Could not commit direct Unicode text.");
        Require(!Edit(player.get(), direct.revision, -1, -1, u8"字😀", -1, -1), "Direct commit reused the revision.");
        TickUntilPlaying(player.get());
        Key(player.get(), 113); // VK_F2 displays the keys received by the direct editor.
        TickUntilPlaying(player.get());
        ExpectText(Snapshot(player.get()), u8"字😀", 0, 0);

        Key(player.get(), 114); // VK_F3 moves focus to a layer without text attention.
        TickUntilPlaying(player.get());
        Require(!Snapshot(player.get()).attention_point_valid, "Attention persisted after focus left.");
        aether_runtime_playback_close(player.get());
        Require(!aether_runtime_playback_get_text_input(player.get(), &paused), "Closed editor remained active.");
        std::cout << "KAG focus, UTF-16 editing, script filters, direct typing, and stale-edit guards passed.\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
