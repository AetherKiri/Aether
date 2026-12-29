"""Generate a KiriKiri game and runtime regression case in a new directory.

Run the case against the generated game/ folder on Android with audio enabled.
Each exit must close the playing stream before the next player is created.
"""

import argparse
import json
from pathlib import Path
import wave


STARTUP = """\
var kag = %[];
var win = new Window();
win.setInnerSize(640, 360);
var primary = new Layer(win, null);
primary.setSize(640, 360);
primary.fillRect(0, 0, 640, 360, 0x348bc9);
primary.visible = true;
win.visible = true;

var sound = new WaveSoundBuffer(win);
sound.open("silence.wav");
sound.looping = true;
sound.play();
"""


def generate(destination):
    destination.mkdir(parents=True)
    game = destination / "game"
    game.mkdir()
    (game / "startup.tjs").write_text(STARTUP, encoding="utf-8")
    with wave.open(str(game / "silence.wav"), "wb") as stream:
        stream.setnchannels(2)
        stream.setsampwidth(2)
        stream.setframerate(48000)
        stream.writeframes(bytes(48000 * 2 * 2))

    steps = [{"type": "snapshot", "label": "start", "after_frames": 16}]
    for session in range(1, 4):
        if session > 1:
            steps.append({"type": "exit_to_library", "label": f"close-{session - 1}", "after_frames": 15})
            steps.append({"type": "reopen", "label": f"open-{session}", "after_frames": 16})
        # GPU playback can present a texture without populating the CPU copy.
        steps.append({"type": "frame", "label": f"playing-{session}", "min_visible_ratio": 0.0})
    case = {"name": "krkr-audio-reopen", "launch_mode": "library", "steps": steps}
    (destination / "case.json").write_text(json.dumps(case, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    generate(parser.parse_args().destination)
