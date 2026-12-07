#!/usr/bin/env python3
"""Validate both import profiles and assign signing per target, never globally."""
import argparse
from pathlib import Path
import plistlib
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
from stage_ios_game_import import GROUP_KEY, configurations, read_project, write_project

INCREASED_MEMORY_LIMIT = "com.apple.developer.kernel.increased-memory-limit"


def configure(project, bundle, team, profiles, export_options):
    data = read_project(project)
    objects = data["objects"]
    targets = [objects[key] for key in objects[data["rootObject"]]["targets"]]
    group = "group." + bundle + ".game-import"
    export_profiles = {}
    expected = {bundle: "com.apple.product-type.application", bundle + ".GameImport": "com.apple.product-type.app-extension"}
    for identifier, profile_path in zip(expected, profiles):
        profile = plistlib.loads(profile_path.read_bytes())
        entitlements = profile.get("Entitlements", {})
        if profile.get("TeamIdentifier") != [team]:
            raise ValueError(f"Profile {profile_path.name} must belong to team {team}")
        if entitlements.get("application-identifier") != team + "." + identifier:
            raise ValueError(f"Profile {profile_path.name} must target {identifier}")
        if group not in entitlements.get(GROUP_KEY, []):
            raise ValueError(f"Profile {profile_path.name} must include App Group {group}; regenerate it after enabling the capability")
        if identifier == bundle:
            cloud = "iCloud." + bundle
            for key in ("com.apple.developer.icloud-container-identifiers", "com.apple.developer.ubiquity-container-identifiers"):
                if cloud not in entitlements.get(key, []) and "*" not in entitlements.get(key, []):
                    raise ValueError(f"App profile must include iCloud container {cloud}; enable iCloud Documents and regenerate the app profile")
            services = entitlements.get("com.apple.developer.icloud-services", [])
            if "CloudDocuments" not in services and "*" not in services:
                raise ValueError("App profile must include iCloud Documents (CloudDocuments)")
        matches = [t for t in targets if t.get("productType") == expected[identifier]
                   and all(c["buildSettings"].get("PRODUCT_BUNDLE_IDENTIFIER") == identifier
                           for c in configurations(objects, t))]
        if len(matches) != 1:
            raise ValueError(f"Expected one staged target with bundle ID {identifier}")
        for config in configurations(objects, matches[0]):
            settings = config["buildSettings"]
            entitlement_path = project.parent / settings["CODE_SIGN_ENTITLEMENTS"].strip('"')
            requested = plistlib.loads(entitlement_path.read_bytes())
            if group not in requested.get(GROUP_KEY, []):
                raise ValueError(f"Target {identifier} is missing its App Group entitlement")
            if requested.get(INCREASED_MEMORY_LIMIT) is True and entitlements.get(INCREASED_MEMORY_LIMIT) is not True:
                raise ValueError(f"Enable Increased Memory Limit for {identifier}, regenerate its provisioning profile, "
                                 "and update the profile used for signing")
            settings.update(CODE_SIGN_STYLE="Manual", DEVELOPMENT_TEAM=team,
                            CODE_SIGN_IDENTITY="Apple Distribution", PROVISIONING_PROFILE_SPECIFIER=profile["UUID"])
        export_profiles[identifier] = profile["UUID"]
    # Write only after all profiles and targets pass validation.
    write_project(project, data)
    export_options.write_bytes(plistlib.dumps({
        "method": "app-store-connect", "teamID": team, "signingStyle": "manual",
        "signingCertificate": "Apple Distribution", "manageAppVersionAndBuildNumber": False,
        "stripSwiftSymbols": True, "uploadSymbols": False, "provisioningProfiles": export_profiles,
    }))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--team-id", required=True)
    parser.add_argument("--app-profile", type=Path, required=True)
    parser.add_argument("--import-profile", type=Path, required=True)
    parser.add_argument("--export-options", type=Path, required=True)
    args = parser.parse_args()
    configure(args.project.resolve(), args.bundle_id, args.team_id,
              [args.app_profile, args.import_profile], args.export_options)
