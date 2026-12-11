"""Cross-check native save locations with Godot for the same game directories."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[1]


def fnv(data, seed=14695981039346656037):
    for byte in data:
        seed = ((seed ^ byte) * 1099511628211) & ((1 << 64) - 1)
    return seed


def godot_hex(value, width=0):
    if value >= 1 << 63:
        value -= 1 << 64
    return format(value, f"0{width}x")


def make_cases(fixture):
    user = fixture / "user"
    user.mkdir()
    cases = []

    def add(directory, runtime, files=None, **extra):
        root = fixture / directory
        root.mkdir(parents=True, exist_ok=True)
        for name, data in (files or {}).items():
            target = root / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        cases.append({"directory": directory, "runtime": runtime, **extra})
        return root

    for name, filename in (
        ("system3", "ADISK.DAT"), ("xsystem35", "MySA.ALD"), ("xsystem4", "GAME.AIN")
    ):
        add(name + " Legacy", name, {filename: b"archive", ".ignoredSA.ALD": b"hidden"})
        identity = fnv(filename.lower().encode() + b"7archive")
        (user / name / f"{identity:x}").mkdir(parents=True)
        add(name + " Local", name, {filename: b"archive", f"savedata/{name}/{identity:x}/save": b"local"})
        add(name + " Missing", name)

    add("Minori", "minori")
    (user / "save").mkdir()
    (user / "save/slot-01.sav").write_bytes(b"unowned old saves")
    add("Mages", "mages", {"RnE/script.cls": b"cls"})
    (user / "saves/rne").mkdir(parents=True)
    add("Mages Unknown", "mages")
    add("SystemNNN", "systemnnn", {"SaV/slot": b"1"})
    add("Siglus", "siglus", {"save_chs/slot": b"2"})

    ons = add("ONS 中文", "onscripter")
    ons_key = "ONS_______-" + godot_hex(fnv(str(ons).encode(), 1469598103934665603), 16)
    (user / "onscripter_saves" / ons_key).mkdir(parents=True)
    add("ONS Local", "onscripter", {"savedata/save1.dat": b"local"})
    cat = add("CatSystem", "catsystem2")
    (user / "catsystem2/savedata" / godot_hex(fnv(str(cat).encode(), 1469598103934665603), 16)).mkdir(parents=True)
    bgi = add("BGI", "bgi")
    (user / "bgi" / godot_hex(fnv(str(bgi).encode()))).mkdir(parents=True)

    add("RenPy", "renpy")
    for runtime in ("tyranoscript", "majiro", "kaguya", "yuris", "systemc"):
        root = add("user/imported/" + runtime, runtime)
        key = hashlib.sha256(str(root).encode()).hexdigest()
        if runtime == "tyranoscript":
            relative = root.relative_to(user).as_posix()
            key = hashlib.sha256(("user://" + relative).encode()).hexdigest()
            legacy = user / "tyrano_saves" / key
        elif runtime == "majiro":
            legacy = user / runtime / key / "savedata"
        elif runtime == "systemc":
            legacy = user / "systemc_games" / key[:24] / "systemc"
        else:
            legacy = user / runtime / key
        legacy.mkdir(parents=True)

    for encoding in ("CP932", "GBK", "CP949", "BIG5", "UTF-8", "unsupported"):
        add("RFVP-" + encoding, "rfvp", {
            "HCB/story.hcb": b"fixture",
            "aether_config.json": json.dumps({"text": {"encoding": encoding}}).encode(),
        }, launch_file="HCB/story.hcb")

    add("WA2", "wa2", {"save_00.sav": b"first", "sysflags.bin": b"unrelated"})
    (user / "wa2").mkdir()
    add("SoftPal", "softpal")
    add("SoftPal Ready", "softpal", {"savedata/softpal/slot": b"present"})
    add("Flash", "flash")
    for runtime in ("kirikiri", "cmvs", "escude", "entisgls", "artemis", "exhibit", "advhd", "n2system"):
        add(runtime, runtime)
    return cases


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("native", type=Path)
    parser.add_argument("godot", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="aether-save-locations-") as directory:
        fixture = Path(directory)
        cases = make_cases(fixture)
        (fixture / "cases.json").write_text(json.dumps(cases), encoding="utf-8")
        subprocess.run([
            str(options.godot), "--headless", "--path", str(REPO / "apps/godot_app"),
            "--script", str(HERE / "godot_locations.gd"), "--", str(fixture),
        ], check=True)
        expected = json.loads((fixture / "godot.json").read_text(encoding="utf-8"))
        for case, wanted in zip(cases, expected):
            result = subprocess.check_output([
                str(options.native), "locations", str(fixture / case["directory"]),
                str(fixture / "user"), case["runtime"], case.get("launch_file", ""),
            ], text=True)
            seen = json.loads(result)
            for mode in ("export", "restore"):
                if seen[mode] != wanted[mode]:
                    raise AssertionError(f'{case["directory"]} {mode}: Godot {wanted[mode]}, native {seen[mode]}')
        print(f"{len(cases)} Godot/native save-location cases matched in both modes")


if __name__ == "__main__":
    main()
