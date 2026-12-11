"""Compare Apple host iCloud folder names with the Godot archive implementation."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("contract", type=Path)
    parser.add_argument("godot", type=Path)
    options = parser.parse_args()
    titles = [
        "  游戏甲  ", "", ".", "..", " .. ", "a/b", "a:b", "a\\b",
        "\tGame. \r", "<Save>?*", "半角日本語🎮", "e\u0301" * 37, "👨‍👩‍👧‍👦" * 12, "A" * 60 + "...",
    ]
    with tempfile.TemporaryDirectory(prefix="aether-cloud-names-") as directory:
        source = Path(directory) / "titles.json"
        expected = Path(directory) / "godot.json"
        source.write_text(json.dumps(titles, ensure_ascii=False), encoding="utf-8")
        subprocess.run([
            str(options.godot), "--headless", "--path", str(HERE.parents[1] / "apps/godot_app"),
            "--script", str(HERE / "godot_cloud_names.gd"), "--", str(source), str(expected),
        ], check=True)
        apple_names = json.loads(subprocess.check_output([str(options.contract), str(source)], text=True))
        godot_names = json.loads(expected.read_text(encoding="utf-8"))
        if apple_names != godot_names:
            raise AssertionError([(title, apple, godot)
                                  for title, apple, godot in zip(titles, apple_names, godot_names)
                                  if apple != godot])
        print(f"Godot and Flutter agree on {len(titles)} iCloud save directory names")


if __name__ == "__main__":
    main()
