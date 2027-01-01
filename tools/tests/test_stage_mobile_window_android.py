from pathlib import Path
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from stage_mobile_window_android import stage


class AndroidTaskTests(unittest.TestCase):
    def test_launcher_preserves_player_above_library(self):
        android = "http://schemas.android.com/apk/res/android"
        for activity in (".GodotApp", "com.godot.game.GodotApp"):
            with self.subTest(activity=activity), tempfile.TemporaryDirectory() as folder:
                build = Path(folder)
                (build / "build.gradle").touch()
                java = build / "src/main/java/com/godot/game/GodotApp.java"
                java.parent.mkdir(parents=True)
                java.write_text("boolean isPiPEnabled;")
                manifest = build / "src/main/AndroidManifest.xml"
                manifest.write_text(f'''<manifest xmlns:android="{android}"><application>
                    <activity android:name="{activity}" android:launchMode="singleInstancePerTask" android:supportsPictureInPicture="true" />
                    <activity android:name=".Other" android:launchMode="singleInstancePerTask" />
                    <activity-alias android:name=".GodotAppLauncher" android:targetActivity="{activity}" />
                </application></manifest>''')
                stage(build)
                stage(build)
                app = ET.parse(manifest).getroot().find("application")
                self.assertEqual([node.get(f"{{{android}}}launchMode") for node in app.findall("activity")],
                                 ["singleTop", "singleInstancePerTask"])
                self.assertEqual([node.get(f"{{{android}}}targetActivity") for node in app.findall("activity-alias")],
                                 [activity] * 3)


if __name__ == "__main__":
    unittest.main()
