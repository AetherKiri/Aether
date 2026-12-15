from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from build_legacy_unity_ios import embedded_splash_patches, initial_focus_patch


class InitialFocusTests(unittest.TestCase):
    def test_only_initial_focus_after_scene_load_is_forced(self):
        resume = "- (void)applicationDidBecomeActive:(id)app\n{\n    UnitySetPlayerFocus(1);\n}\n"
        resign = "- (void)applicationWillResignActive:(id)app\n{\n    UnitySetPlayerFocus(0);\n}\n"
        start = ("- (void)startUnity:(id)app\n{\n    UnityLoadApplication();\n"
                 "    [self showGameUI];\n    UnitySetPlayerFocus(1);\n}\n")
        source = resume + start + resign
        patched = source.replace(*initial_focus_patch(source))
        self.assertEqual(patched, resume + start.replace("UnitySetPlayerFocus(1)", "SetPlayerFocus(true, true)") + resign)

    def test_unrecognized_startup_sequence_fails_build(self):
        focus = "    UnitySetPlayerFocus(1);\n"
        load = "    UnityLoadApplication();\n"
        for body in (load, focus + load, load + focus + focus):
            with self.subTest(body=body), self.assertRaises(ValueError):
                initial_focus_patch("- (void)startUnity:(id)app\n{\n" + body + "}\n")


class EmbeddedSplashTests(unittest.TestCase):
    def test_programmatic_host_launch(self):
        for literal in ('@"', '"'):
            with self.subTest(literal=literal):
                source = (
                    'assert(launchScreen != nil && ' + literal +
                    'UILaunchStoryboardName key is missing from info.plist");\n'
                    'assert(other);\n'
                    'const bool hasXIB = lookupNib();\n'
                    'window.rootViewController = self;\n    self.view = _splash;\n\n'
                    '    [window addSubview: _splash];\n    [window bringSubviewToFront: _splash];'
                )
                for old, new in embedded_splash_patches(source):
                    self.assertEqual(source.count(old), 1)
                    source = source.replace(old, new)
                self.assertNotIn("assert(launchScreen", source)
                self.assertIn("assert(other);", source)
                self.assertLess(source.index("if (!launchScreen.length)"), source.index("return;"))
                self.assertLess(source.index("return;"), source.index("lookupNib()"))
                self.assertLess(source.index("self.view ="), source.index("window.rootViewController ="))
                self.assertNotIn("addSubview:", source)

    def test_other_trampolines_unchanged(self):
        self.assertEqual(embedded_splash_patches("assert(other);\nconst bool hasXIB = lookupNib();"), [])


if __name__ == "__main__":
    unittest.main()
