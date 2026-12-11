import importlib.util
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
import stage_ios_game_import as stage
import stage_renpy_ios

spec = importlib.util.spec_from_file_location("ios_signing", REPO / ".github/scripts/configure-ios-signing.py")
signing = importlib.util.module_from_spec(spec)
spec.loader.exec_module(signing)


@unittest.skipUnless(sys.platform == "darwin", "Requires Apple Foundation and Xcode project tools")
class IOSGameImportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.project = self.root / "Aether.xcodeproj"
        self.project.mkdir()
        self.bundle = "org.aether.test"
        self.group = "group." + self.bundle + ".game-import"
        stage.write_plist(self.root / "Info.plist", {"CFBundleShortVersionString": "2.0", "CFBundleVersion": "5",
                          "CFBundleDocumentTypes": [{"CFBundleTypeName": "Existing", "LSItemContentTypes": ["public.text"]}]})
        stage.write_plist(self.root / "Host.entitlements", {
            "com.apple.developer.existing": True, signing.INCREASED_MEMORY_LIMIT: True,
        })
        settings = {"PRODUCT_BUNDLE_IDENTIFIER": self.bundle, "INFOPLIST_FILE": "Info.plist",
                    "CODE_SIGN_ENTITLEMENTS": "Host.entitlements", "OTHER_LDFLAGS": ["-force_load", "engine.a"]}
        stage.write_project(self.project, {"archiveVersion": "1", "objectVersion": "56", "rootObject": "ROOT", "objects": {
            "ROOT": {"isa": "PBXProject", "targets": ["APP"], "mainGroup": "GROUP", "productRefGroup": "PRODUCTS"},
            "GROUP": {"isa": "PBXGroup", "children": ["PRODUCTS"]},
            "PRODUCTS": {"isa": "PBXGroup", "children": []},
            "APP": {"isa": "PBXNativeTarget", "productType": "com.apple.product-type.application",
                    "buildConfigurationList": "CONFIGS", "buildPhases": ["RESOURCES"], "dependencies": []},
            "RESOURCES": {"isa": "PBXResourcesBuildPhase", "files": []},
            "CONFIGS": {"isa": "XCConfigurationList", "buildConfigurations": ["DEBUG", "RELEASE"]},
            "DEBUG": {"isa": "XCBuildConfiguration", "name": "Debug", "buildSettings": settings},
            "RELEASE": {"isa": "XCBuildConfiguration", "name": "Release", "buildSettings": settings},
        }})

    def test_staging_is_idempotent_and_embeds_a_separately_signed_extension(self):
        stage.stage(self.project)
        first = (self.project / "project.pbxproj").read_bytes()
        stage.stage(self.project)
        self.assertEqual(first, (self.project / "project.pbxproj").read_bytes())
        data = stage.read_project(self.project)
        objects = data["objects"]
        self.assertEqual(len(objects["ROOT"]["targets"]), 2)
        app = objects["APP"]
        dependency = objects[app["dependencies"][0]]
        extension = objects[dependency["target"]]
        self.assertEqual(extension["productType"], "com.apple.product-type.app-extension")
        for config in stage.configurations(objects, extension):
            self.assertEqual(config["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"], self.bundle + ".GameImport")
            self.assertEqual(config["buildSettings"]["OTHER_LDFLAGS"], [])
            self.assertEqual(config["buildSettings"]["MARKETING_VERSION"], "2.0")
            self.assertEqual(config["buildSettings"]["CURRENT_PROJECT_VERSION"], "5")
        phases = [objects[key] for key in app["buildPhases"]]
        self.assertEqual(sum(p.get("dstSubfolderSpec") == "13" for p in phases), 1)
        host_entitlements = plistlib.loads((self.root / "Host.entitlements").read_bytes())
        self.assertTrue(host_entitlements["com.apple.developer.existing"])
        self.assertIs(host_entitlements[signing.INCREASED_MEMORY_LIMIT], True)
        extension_entitlements = plistlib.loads((self.root / "AetherGameImport/GameImport.entitlements").read_bytes())
        self.assertNotIn(signing.INCREASED_MEMORY_LIMIT, extension_entitlements)
        self.assertEqual(host_entitlements[stage.GROUP_KEY], [self.group])
        info = plistlib.loads((self.root / "Info.plist").read_bytes())
        self.assertEqual(len(info["CFBundleDocumentTypes"]), 2)
        self.assertIn("public.folder", info["CFBundleDocumentTypes"][1]["LSItemContentTypes"])
        self.assertIn("public.data", info["CFBundleDocumentTypes"][1]["LSItemContentTypes"])
        self.assertEqual(info["AetherImportAppGroup"], self.group)
        cloud = "iCloud." + self.bundle
        self.assertEqual(info["AetherSaveCloudContainer"], cloud)
        self.assertEqual(info["NSUbiquitousContainers"][cloud]["NSUbiquitousContainerName"], "aether")
        self.assertEqual(host_entitlements["com.apple.developer.icloud-container-identifiers"], [cloud])
        self.assertEqual(host_entitlements["com.apple.developer.icloud-services"], ["CloudDocuments"])
        # Ren'Py staging must still select the app after adding an extension.
        runtime = self.root / "runtime"
        (runtime / "renpy-runtime").mkdir(parents=True)
        (runtime / "Frameworks").mkdir()
        stage_renpy_ios.stage(self.project, runtime)

    def test_flutter_action_is_opt_in_and_preserves_runner_features(self):
        # Exercise the actual Runner graph in an isolated staged copy.
        ios = REPO / "apps/flutter_app/ios"
        runner_root = self.root / "flutter"
        project = runner_root / "Runner.xcodeproj"
        project.mkdir(parents=True)
        shutil.copy2(ios / "Runner.xcodeproj/project.pbxproj", project)
        (runner_root / "Runner").mkdir()
        shutil.copy2(ios / "Runner/Info.plist", runner_root / "Runner/Info.plist")
        info = runner_root / "Runner/Info.plist"
        original_info = plistlib.loads(info.read_bytes())
        original = stage.read_project(project)
        runner_id, runner = stage.app_target(original)
        self.assertFalse(runner["dependencies"])
        self.assertNotIn("AetherImportAppGroup", original_info)
        host_entitlements = self.root / "existing-flutter.entitlements"
        stage.write_plist(host_entitlements, {"com.apple.developer.icloud-services": ["CloudDocuments"]})
        kwargs = dict(flutter_group=self.group, flutter_bundle=self.bundle, flutter_host_entitlements=host_entitlements)
        stage.stage(project, **kwargs)
        staged = (project / "project.pbxproj").read_bytes()
        stage.stage(project, **kwargs)
        self.assertEqual((project / "project.pbxproj").read_bytes(), staged)
        data = stage.read_project(project)
        objects = data["objects"]
        runner = objects[runner_id]
        extension = objects[objects[runner["dependencies"][0]]["target"]]
        self.assertEqual(extension["productType"], "com.apple.product-type.app-extension")
        self.assertEqual(len(runner["dependencies"]), 1)
        runner_phases = [objects[phase] for phase in runner["buildPhases"]]
        self.assertEqual(sum(phase.get("dstSubfolderSpec") == "13" for phase in runner_phases), 1)
        phase_names = [phase.get("name") for phase in runner_phases]
        self.assertLess(phase_names.index("Embed Game Import Extension"), phase_names.index("Thin Binary"))
        phases = {objects[key]["isa"]: objects[key] for key in extension["buildPhases"]}
        self.assertEqual(len(phases["PBXSourcesBuildPhase"]["files"]), 2)
        self.assertEqual(len(phases["PBXResourcesBuildPhase"]["files"]), 2)
        self.assertEqual(phases["PBXFrameworksBuildPhase"]["files"], [])
        for cfg in stage.configurations(objects, extension):
            settings = cfg["buildSettings"]
            self.assertEqual(settings["PRODUCT_BUNDLE_IDENTIFIER"], self.bundle + ".GameImport")
            self.assertEqual(settings["APPLICATION_EXTENSION_API_ONLY"], "YES")
            self.assertEqual(settings["MARKETING_VERSION"], "$(FLUTTER_BUILD_NAME)")
            self.assertEqual(settings["CURRENT_PROJECT_VERSION"], "$(FLUTTER_BUILD_NUMBER)")
            self.assertEqual(objects[cfg["baseConfigurationReference"]]["path"], "AetherGameImport/FlutterVersion.xcconfig")
        extension_info = plistlib.loads((runner_root / "AetherGameImport/Info.plist").read_bytes())
        self.assertEqual(extension_info["AetherImportAppGroup"], self.group)
        self.assertEqual(extension_info["NSExtension"]["NSExtensionPointIdentifier"], "com.apple.ui-services")
        self.assertEqual(extension_info["NSExtension"]["NSExtensionPrincipalClass"], "GameImportActionViewController")
        extension_entitlements = plistlib.loads((runner_root / "AetherGameImport/GameImport.entitlements").read_bytes())
        self.assertEqual(extension_entitlements, {stage.GROUP_KEY: [self.group]})
        for cfg in stage.configurations(objects, runner):
            settings = cfg["buildSettings"]
            self.assertEqual(settings["PRODUCT_BUNDLE_IDENTIFIER"], self.bundle)
            self.assertEqual(settings["CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]"], settings["CODE_SIGN_ENTITLEMENTS"])
            actual = plistlib.loads((runner_root / settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes())
            self.assertEqual(actual, {"com.apple.developer.icloud-services": ["CloudDocuments"], stage.GROUP_KEY: [self.group]})
        self.assertEqual(plistlib.loads(info.read_bytes()), {**original_info, "AetherImportAppGroup": self.group})

    def profiles(self, include_group=True, include_cloud=True):
        paths = []
        for index, bundle in enumerate((self.bundle, self.bundle + ".GameImport")):
            path = self.root / f"profile-{index}.plist"
            stage.write_plist(path, {"UUID": f"profile-{index}", "TeamIdentifier": ["TEAM"],
                                   "Entitlements": {"application-identifier": "TEAM." + bundle,
                                                    stage.GROUP_KEY: [self.group] if include_group else [],
                                                    **({signing.INCREASED_MEMORY_LIMIT: True} if index == 0 else {}),
                                                    **({"com.apple.developer.icloud-container-identifiers": ["iCloud." + self.bundle],
                                                        "com.apple.developer.ubiquity-container-identifiers": ["iCloud." + self.bundle],
                                                        "com.apple.developer.icloud-services": ["CloudDocuments"]} if index == 0 and include_cloud else {})}})
            paths.append(path)
        return paths

    def test_signing_assigns_each_profile_to_its_own_bundle(self):
        stage.stage(self.project)
        options = self.root / "ExportOptions.plist"
        signing.configure(self.project, self.bundle, "TEAM", self.profiles(), options)
        exported = plistlib.loads(options.read_bytes())
        self.assertEqual(exported["provisioningProfiles"], {self.bundle: "profile-0", self.bundle + ".GameImport": "profile-1"})
        data = stage.read_project(self.project)
        for index, key in enumerate(data["objects"]["ROOT"]["targets"]):
            for config in stage.configurations(data["objects"], data["objects"][key]):
                self.assertEqual(config["buildSettings"]["PROVISIONING_PROFILE_SPECIFIER"], f"profile-{index}")

    def test_missing_group_fails_before_changing_project(self):
        stage.stage(self.project)
        original = (self.project / "project.pbxproj").read_bytes()
        with self.assertRaisesRegex(ValueError, "must include App Group"):
            signing.configure(self.project, self.bundle, "TEAM", self.profiles(False), self.root / "export.plist")
        self.assertEqual(original, (self.project / "project.pbxproj").read_bytes())
        self.assertFalse((self.root / "export.plist").exists())

    @unittest.skipUnless(shutil.which("xcrun"), "Requires Swift")
    def test_save_sync_replacement_and_recovery(self):
        executable = self.root / "sync-tests"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", str(REPO / "bridge/native_host/apple/AppleSaveSyncStore.swift"),
                        str(REPO / "bridge/native_host/apple/AppleSaveSync.swift"),
                        str(REPO / "bridge/native_host/apple/AppleSaveSyncGame.swift"),
                        str(REPO / "bridge/godot_extension/src/apple_save_sync_bridge.swift"),
                        str(REPO / "tests/ios/SaveSyncStoreTests.swift"), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)

    def test_missing_cloud_capability_is_actionable(self):
        stage.stage(self.project)
        original = (self.project / "project.pbxproj").read_bytes()
        with self.assertRaisesRegex(ValueError, "must include iCloud container"):
            signing.configure(self.project, self.bundle, "TEAM", self.profiles(include_cloud=False), self.root / "export.plist")
        self.assertEqual(original, (self.project / "project.pbxproj").read_bytes())

    def test_old_app_profile_cannot_sign_the_increased_memory_entitlement(self):
        stage.stage(self.project)
        profiles = self.profiles()
        profile = plistlib.loads(profiles[0].read_bytes())
        del profile["Entitlements"][signing.INCREASED_MEMORY_LIMIT]
        stage.write_plist(profiles[0], profile)
        original = (self.project / "project.pbxproj").read_bytes()
        options = self.root / "ExportOptions.plist"
        with self.assertRaisesRegex(ValueError, "Enable Increased Memory Limit"):
            signing.configure(self.project, self.bundle, "TEAM", profiles, options)
        self.assertEqual(original, (self.project / "project.pbxproj").read_bytes())
        self.assertFalse(options.exists())

    def test_apple_wildcard_icloud_service_profile(self):
        stage.stage(self.project)
        profiles = self.profiles()
        profile = plistlib.loads(profiles[0].read_bytes())
        profile["Entitlements"]["com.apple.developer.icloud-services"] = "*"
        stage.write_plist(profiles[0], profile)
        signing.configure(self.project, self.bundle, "TEAM", profiles, self.root / "export.plist")

    @unittest.skipUnless(shutil.which("xcrun"), "Requires Swift")
    def test_native_folder_copy_and_crash_recovery(self):
        executable = self.root / "store-tests"
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", str(REPO / "bridge/ios_game_import/GameImportStore.swift"),
                        str(REPO / "tests/ios/GameImportStoreTests.swift"), "-o", str(executable)], check=True)
        subprocess.run([str(executable)], check=True)


if __name__ == "__main__":
    unittest.main()
