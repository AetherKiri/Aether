import io
from pathlib import Path
import plistlib
import runpy
import tarfile
import tempfile
import unittest
import zipfile


CHECKER = runpy.run_path(str(Path(__file__).resolve().parents[2] /
                             ".github/scripts/verify-nexas-release.py"))
VERIFY = CHECKER["verify"]
MARKERS = b"".join(CHECKER["REQUIRED_MARKERS"])


class ReleaseImages(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_apple_and_android_archives(self):
        for suffix, name, magic in [
                ("apk", "lib/arm64-v8a/libaether_kiri_godot.so", CHECKER["ELF"]),
                ("ipa", "Payload/Game.app/Aether", CHECKER["MACHO"]),
                ("zip", "Aether.app/" + CHECKER["MAC_LIBRARY"], CHECKER["MACHO"])]:
            path = self.root / ("release." + suffix)
            for included in (True, False):
                with self.subTest(suffix=suffix, included=included):
                    with zipfile.ZipFile(path, "w") as archive:
                        if suffix == "ipa":
                            archive.writestr("Payload/Game.app/Info.plist",
                                             plistlib.dumps({"CFBundleExecutable": "Aether"}))
                        archive.writestr("scripts.pck", MARKERS)
                        archive.writestr(name, magic + (MARKERS if included else b""))
                    if included:
                        VERIFY(path)
                    else:
                        with self.assertRaisesRegex(ValueError, "missing NeXAS"):
                            VERIFY(path)

    def test_uncompressed_ios_app(self):
        app = self.root / "Aether.app"
        app.mkdir()
        (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Aether"}))
        (app / "Aether").write_bytes(CHECKER["MACHO"] + MARKERS)
        VERIFY(app)

    def test_linux_archive_and_stream_boundary(self):
        path = self.root / "release.tar.gz"
        data = CHECKER["ELF"] + bytes(1024 * 1024 - 2) + MARKERS
        with tarfile.open(path, "w:gz") as archive:
            item = tarfile.TarInfo("./libaether_kiri_godot.so")
            item.size = len(data)
            archive.addfile(item, io.BytesIO(data))
        VERIFY(path)

    def test_rejects_non_native_file_or_incomplete_image(self):
        for data in (MARKERS, CHECKER["MACHO"] + CHECKER["REQUIRED_MARKERS"][0]):
            with self.assertRaises(ValueError):
                CHECKER["require_image"](io.BytesIO(data), CHECKER["MACHO"])

    def test_rejects_a_provider_predating_full_kiss(self):
        old_image = CHECKER["MACHO"] + b"nexas.window_focused\0nexas.focus_held_keys\0"
        with self.assertRaisesRegex(ValueError, "furukiss"):
            CHECKER["require_image"](io.BytesIO(old_image), CHECKER["MACHO"])
