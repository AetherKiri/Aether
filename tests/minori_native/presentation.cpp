#include "aether/native_host/minori_presentation.h"

#include <iostream>
#include <stdexcept>

namespace {
using aether::native_host::MinoriPresentation;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void Exercise() {
    MinoriPresentation presentation;
    Check(!presentation.Handle({"minori_audio", "unrelated"}), "pass audio through to the media host");
    Check(!presentation.TakeOverlay(), "empty state does not publish");
    Check(presentation.Handle({"minori_message", "奏\t台詞です\t4\t1,2,3,4"}), "accept provider dialogue");
    presentation.Tick(16);
    auto overlay = presentation.TakeOverlay();
    Check(overlay && overlay->labels.size() == 2, "display speaker and dialogue independently");
    Check(overlay->labels[0].text == "奏" && overlay->labels[0].y == 552, "place speaker on logical canvas");
    Check(overlay->labels[1].text == "台詞です" && overlay->labels[1].visible_characters == 1 &&
        overlay->labels[1].y == 590, "keep the full text and reveal the first Unicode character");
    presentation.Tick(99);
    Check(!presentation.TakeOverlay(), "do not advance before the next reveal step");
    presentation.Tick(1);
    overlay = presentation.TakeOverlay();
    Check(overlay && overlay->labels[1].visible_characters == 2, "advance at the native cadence");
    presentation.Handle({"minori_message_reveal", ""});
    overlay = presentation.TakeOverlay();
    Check(overlay && overlay->labels[1].visible_characters == -1, "show the entire line on reveal");

    presentation.Handle({"minori_save_slots", "4\t230.5\t180\t170\t72\t回憶\n10\t90\t15\t40\t42\tInvalid"});
    presentation.Handle({"presentation_sprite", "message_wait\twait.png\t3\t100\t1138\t674\t1"});
    presentation.Tick(200);
    overlay = presentation.TakeOverlay();
    Check(overlay && overlay->labels.size() == 3 && overlay->labels[0].text == "Slot 5\n回憶" &&
        overlay->labels[0].x == 230.5 && overlay->labels[0].width == 170, "render valid save labels at provider coordinates");
    Check(overlay->sprite && overlay->sprite->frames == 3 && overlay->sprite->frame == 2 &&
        overlay->sprite->x == 1138, "animate the frame strip at the provider position");
    presentation.Handle({"minori_save_slots", ""});
    presentation.Handle({"minori_message", ""});
    presentation.Handle({"presentation_sprite", "message_wait\twait.png\t3\t100\t1138\t674\t0"});
    overlay = presentation.TakeOverlay();
    Check(overlay && overlay->labels.empty() && !overlay->sprite, "clear labels and sprite on scene changes");
    Check(MinoriPresentation::Choices("選択\n\n戻る\n") == std::vector<std::string>{"選択", "戻る"},
        "retain choice order and discard empty rows");
    Check(MinoriPresentation::Choices("1\n2\n3\n4\n5").empty(), "reject invalid choice count");
}
} // namespace

int main() {
    try {
        Exercise();
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
