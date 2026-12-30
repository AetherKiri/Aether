extends SceneTree

const APP_UPDATER_SCRIPT = preload("res://scripts/app_updater.gd")

var failed := false

func _asset(filename: String, url: String) -> Dictionary:
    return {"name": filename, "browser_download_url": url, "state": "uploaded", "size": 1024}

func _init() -> void:
    call_deferred("_run")

func _run() -> void:
    # 1. Test version comparison
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6", "1.0.5") == 1, "1.0.6 should be greater than 1.0.5")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.5", "1.0.6") == -1, "1.0.5 should be less than 1.0.6")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.5", "1.0.5") == 0, "1.0.5 should equal 1.0.5")
    _assert(APP_UPDATER_SCRIPT.compare_versions("v1.0.6", "1.0.5") == 1, "v1.0.6 should be greater than 1.0.5")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.1.0", "1.0.9") == 1, "1.1.0 should be greater than 1.0.9")
    _assert(APP_UPDATER_SCRIPT.compare_versions("2.0.0", "1.99.99") == 1, "2.0.0 should be greater than 1.99.99")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6-alpha.1", "1.0.6") == -1, "1.0.6-alpha.1 should be less than 1.0.6")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6", "1.0.6-alpha.1") == 1, "1.0.6 should be greater than 1.0.6-alpha.1")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6-alpha.2", "1.0.6-alpha.1") == 1, "alpha.2 should be greater than alpha.1")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6-alpha.10", "1.0.6-alpha.2") == 1, "alpha.10 should be greater than alpha.2")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6-alpha.2", "1.0.6-alpha.10") == -1, "alpha.2 should be less than alpha.10")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6-alpha.beta", "1.0.6-alpha.1") == 1, "non-numeric should have higher precedence than numeric")
    _assert(APP_UPDATER_SCRIPT.compare_versions("1.0.6-beta", "1.0.6-alpha") == 1, "beta should be greater than alpha")

    # 1b. Android mirror URL construction and pre-mirror fallback
    var expected_mirror := "https://dl.colorcard.cc/android/1.1.2/Aether-1.1.2-android.apk"
    _assert(APP_UPDATER_SCRIPT.android_download_url("1.1.2") == expected_mirror, "1.1.2 should use the R2 mirror")
    _assert(APP_UPDATER_SCRIPT.android_download_url("v1.1.2") == expected_mirror, "v1.1.2 should normalize to the R2 mirror")
    _assert(APP_UPDATER_SCRIPT.android_download_url("1.1.1") == "", "1.1.1 should fall back to GitHub")
    _assert(
        APP_UPDATER_SCRIPT.android_download_url("1.1.3-beta.1") == "https://dl.colorcard.cc/android/1.1.3-beta.1/Aether-1.1.3-beta.1-android.apk",
        "Prereleases after the mirror cutoff should use the R2 mirror"
    )

    # 1c. Mirror probe fallback decisions (success, missing, server error, timeout)
    var probe_fallback := "https://github.com/AetherKiri/Aether/releases/download/v1.1.2/AetherKiri-1.1.2-android.apk"
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe(expected_mirror, probe_fallback, HTTPRequest.RESULT_SUCCESS, 200) == expected_mirror,
        "Reachable mirror should stay selected"
    )
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe(expected_mirror, probe_fallback, HTTPRequest.RESULT_SUCCESS, 302) == expected_mirror,
        "Redirected mirror should stay selected"
    )
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe(expected_mirror, probe_fallback, HTTPRequest.RESULT_SUCCESS, 404) == probe_fallback,
        "Missing mirror object should fall back to GitHub"
    )
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe(expected_mirror, probe_fallback, HTTPRequest.RESULT_SUCCESS, 500) == probe_fallback,
        "Mirror server error should fall back to GitHub"
    )
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe(expected_mirror, probe_fallback, HTTPRequest.RESULT_TIMEOUT, 0) == probe_fallback,
        "Mirror timeout should fall back to GitHub"
    )
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe(expected_mirror, probe_fallback, HTTPRequest.RESULT_CANT_CONNECT, 0) == probe_fallback,
        "Unreachable mirror should fall back to GitHub"
    )
    _assert(
        APP_UPDATER_SCRIPT._download_url_after_probe("", probe_fallback, HTTPRequest.RESULT_SUCCESS, 200) == probe_fallback,
        "Empty mirror URL should fall back to GitHub"
    )

    var immediate_result := [""]
    APP_UPDATER_SCRIPT.resolve_download_url(
        null,
        expected_mirror,
        probe_fallback,
        func(url: String): immediate_result[0] = url
    )
    _assert(immediate_result[0] == probe_fallback, "Invalid probe node should fall back to GitHub")

    var probe_node := Node.new()
    root.add_child(probe_node)
    immediate_result[0] = ""
    APP_UPDATER_SCRIPT.resolve_download_url(
        probe_node,
        "",
        probe_fallback,
        func(url: String): immediate_result[0] = url
    )
    _assert(immediate_result[0] == probe_fallback, "Empty mirror should resolve immediately to GitHub")
    probe_node.queue_free()

    # 2. Test release picking logic with prerelease filtering
    var beta := {"tag_name": "v1.0.7-beta.1", "prerelease": true, "assets": [_asset("beta.apk", "https://example.com/beta.apk")]}
    var stable := {"tag_name": "v1.0.6", "assets": [_asset("stable.apk", "https://example.com/stable.apk")]}
    var mock_releases := [beta, stable]

    var stable_picked := APP_UPDATER_SCRIPT._pick_release(mock_releases, false, "Android")
    _assert(stable_picked.get("tag_name") == "v1.0.6", "Should pick stable v1.0.6 when include_prerelease is false")

    var beta_picked := APP_UPDATER_SCRIPT._pick_release(mock_releases, true, "Android")
    _assert(beta_picked.get("tag_name") == "v1.0.7-beta.1", "Should pick beta v1.0.7-beta.1 when include_prerelease is true")

    _test_pending_release()
    _test_manifest()

    # 3. Test markdown to bbcode conversion
    var sample_md := "### What's Changed\n* Added **cool feature** in `app.gd` by @developer\n[Link](https://github.com)"
    var bb := APP_UPDATER_SCRIPT.markdown_to_bbcode(sample_md)
    _assert(bb.contains("[b]What's Changed[/b]"), "Heading 3 should become bold")
    _assert(bb.contains("• Added [b]cool feature[/b] in [code]app.gd[/code] by [b]@developer[/b]"), "Bullet and bold/code/mention should convert")
    _assert(bb.contains("[url=https://github.com]Link[/url]"), "Markdown link should convert to bbcode url")

    # 4. Test macOS direct zip URL and Android APK URL parsing
    var mock_release_data := {
        "tag_name": "1.0.6",
        "body": "Test release",
        "assets": [
            _asset("AetherKiri-1.0.6-android.apk", "https://custom.com/apk"),
            _asset("AetherKiri-1.0.6-macos.zip", "https://custom.com/macos.zip"),
            _asset("AetherKiri-1.0.6-macos-app-store.pkg", "https://custom.com/pkg")
        ]
    }
    var res_tracker: Array = [false]
    var test_cb := func(status: int, info: Dictionary):
        res_tracker[0] = true
        _assert(status == APP_UPDATER_SCRIPT.CheckStatus.SUCCESS_HAS_UPDATE, "Should report update")
        _assert(info.get("github_macos_url") == "https://custom.com/macos.zip", "Should extract github_macos_url")
        _assert(info.get("github_apk_url") == "https://custom.com/apk", "Should extract github_apk_url")
        _assert(info.get("android_download_url") == "", "Pre-mirror versions should not advertise a mirror URL")

    APP_UPDATER_SCRIPT._finish_with_release_data(mock_release_data, "1.0.5", false, "macOS", test_cb)
    _assert(res_tracker[0], "Callback should be invoked")

    # 4b. Mirrored Android release advertises the R2 URL and keeps the GitHub fallback
    var mirror_release_data := {
        "tag_name": "v1.1.2",
        "body": "Mirrored release",
        "assets": [
            _asset("AetherKiri-1.1.2-android.apk", probe_fallback),
        ],
    }
    var mirror_tracker := [false]
    APP_UPDATER_SCRIPT._finish_with_release_data(mirror_release_data, "1.1.1", false, "Android", func(status: int, info: Dictionary):
        mirror_tracker[0] = true
        _assert(status == APP_UPDATER_SCRIPT.CheckStatus.SUCCESS_HAS_UPDATE, "Mirrored release should report update")
        _assert(info.get("android_download_url") == "https://dl.colorcard.cc/android/1.1.2/AetherKiri-1.1.2-android.apk", "Legacy releases should keep their original R2 URL")
        _assert(
            info.get("github_apk_url") == "https://github.com/AetherKiri/Aether/releases/download/v1.1.2/AetherKiri-1.1.2-android.apk",
            "GitHub asset should remain the fallback"
        )
    )
    _assert(mirror_tracker[0], "Mirrored release callback should be invoked")

    # 5. Test is_mac_app_store callable without crash
    var mas_check: bool = APP_UPDATER_SCRIPT.is_mac_app_store()
    _assert(mas_check is bool, "is_mac_app_store should return a boolean")

    # 6. Test is_prerelease detection
    _assert(APP_UPDATER_SCRIPT.is_prerelease("1.0.7-alpha.1") == true, "1.0.7-alpha.1 should be recognized as prerelease")
    _assert(APP_UPDATER_SCRIPT.is_prerelease("v1.0.6-beta.2") == true, "v1.0.6-beta.2 should be recognized as prerelease")
    _assert(APP_UPDATER_SCRIPT.is_prerelease("1.0.6") == false, "1.0.6 should not be recognized as prerelease")
    _assert(APP_UPDATER_SCRIPT.is_prerelease("v1.0.5") == false, "v1.0.5 should not be recognized as prerelease")

    # 7. Test Apple TestFlight update bypass (iOS and macOS TestFlight)
    OS.set_environment("AETHERKIRI_SIMULATE_TESTFLIGHT", "1")
    _assert(APP_UPDATER_SCRIPT.is_apple_testflight("1.0.6") == true, "AETHERKIRI_SIMULATE_TESTFLIGHT should force TestFlight mode")
    _assert(APP_UPDATER_SCRIPT.is_ios_testflight("1.0.6") == true, "is_ios_testflight alias should work")
    var tf_callback_invoked := [false]
    var dummy_node := Node.new()
    root.add_child(dummy_node)
    APP_UPDATER_SCRIPT.check_for_updates(
        dummy_node,
        "1.0.7-alpha.1",
        true,
        false,
        func(status: int, info: Dictionary):
            tf_callback_invoked[0] = true
            _assert(status == APP_UPDATER_SCRIPT.CheckStatus.SUCCESS_NO_UPDATE, "TestFlight build should report no update")
            _assert(bool(info.get("is_testflight", false)) == true, "info should contain is_testflight = true")
    )
    _assert(tf_callback_invoked[0], "TestFlight update callback should execute immediately without network")
    dummy_node.queue_free()
    OS.set_environment("AETHERKIRI_SIMULATE_TESTFLIGHT", "")

    # 8. Test macOS channels: Mac App Store vs Mac TestFlight vs GitHub
    OS.set_environment("AETHERKIRI_SIMULATE_APP_STORE", "1")
    _assert(APP_UPDATER_SCRIPT.is_mac_app_store() == true, "Simulated MAS receipt should return true")
    _assert(APP_UPDATER_SCRIPT.is_apple_testflight("1.0.7-alpha.1") == true, "Mac MAS build with alpha should be treated as Mac TestFlight")
    _assert(APP_UPDATER_SCRIPT.is_apple_testflight("1.0.6") == false, "Mac MAS build with clean version should be treated as production MAS")
    OS.set_environment("AETHERKIRI_SIMULATE_APP_STORE", "")

    # 9. Test Aether-prefixed assets parsing
    var mock_aether_assets := {
        "tag_name": "v1.0.7",
        "body": "Aether release",
        "assets": [
            _asset("Aether-1.0.7-android.apk", "https://github.com/Aether/apk"),
            _asset("Aether-1.0.7-macos.zip", "https://github.com/Aether/macos.zip"),
        ]
    }
    var aether_tracker := [false]
    APP_UPDATER_SCRIPT._finish_with_release_data(mock_aether_assets, "1.0.6", false, "Android", func(status: int, info: Dictionary):
        aether_tracker[0] = true
        _assert(status == APP_UPDATER_SCRIPT.CheckStatus.SUCCESS_HAS_UPDATE, "Should report update")
        _assert(info.get("github_macos_url") == "https://github.com/Aether/macos.zip", "Should extract Aether-1.0.7-macos.zip")
        _assert(info.get("github_apk_url") == "https://github.com/Aether/apk", "Should extract Aether-1.0.7-android.apk")
    )
    _assert(aether_tracker[0], "Aether asset parsing callback should be invoked")

    if failed:
        quit(1)
        return
    print("app_updater_test: PASS")
    quit(0)

func _test_pending_release() -> void:
    var pending := {"tag_name": "1.2.8", "assets": []}
    var previous := {"tag_name": "1.2.7", "assets": [_asset("AetherKiri-1.2.7-android.apk", "https://example.com/old.apk")]}
    var releases := [pending, previous]
    var no_update := []
    var on_checked := func(status: int, _info: Dictionary): no_update.append(status)
    APP_UPDATER_SCRIPT._finish_with_release_data(pending, "1.2.7", false, "Android", on_checked)
    APP_UPDATER_SCRIPT._finish_with_release_data(releases, "1.2.7", false, "Android", on_checked)
    _assert(no_update == [APP_UPDATER_SCRIPT.CheckStatus.SUCCESS_NO_UPDATE, APP_UPDATER_SCRIPT.CheckStatus.SUCCESS_NO_UPDATE], "An empty release must not prompt users on the latest downloadable version")

    var apk := _asset("Aether-1.2.8-android.apk", "https://example.com/new.apk")
    var mac := _asset("Aether-1.2.8-macos.zip", "https://example.com/new.zip")
    pending.assets = [mac, apk]
    apk.state = "starter"
    var android := APP_UPDATER_SCRIPT._pick_release(releases, false, "Android")
    _assert(android.get("latest_version") == "1.2.7", "An unfinished APK must not hide a previous downloadable release")
    _assert(android.get("github_apk_url") == "https://example.com/old.apk", "The download must match the selected release")
    var macos := APP_UPDATER_SCRIPT._pick_release(releases, false, "macOS")
    _assert(macos.get("latest_version") == "1.2.8", "macOS can update as soon as its ZIP is ready")
    _assert(macos.get("github_apk_url") == "" and macos.get("android_download_url") == "", "Missing APKs must not generate GitHub or mirror links")
    _assert(APP_UPDATER_SCRIPT._pick_release(releases, false, "Linux").is_empty(), "Linux must wait for its archive")
    pending.assets.append(_asset("Aether-1.2.8-linux-x86_64.tar.gz", "https://example.com/linux.tar.gz"))
    _assert(not APP_UPDATER_SCRIPT._pick_release(releases, false, "Linux").is_empty(), "Linux should recognize the published archive")

    apk.state = "uploaded"
    apk.size = 0
    _assert(APP_UPDATER_SCRIPT._pick_release([pending], false, "Android").is_empty(), "Empty APKs must be ignored")
    apk.size = 1024
    apk.browser_download_url = " "
    _assert(APP_UPDATER_SCRIPT._pick_release([pending], false, "Android").is_empty(), "An APK needs a real download URL")
    apk.browser_download_url = "https://example.com/new.apk"
    pending.draft = true
    _assert(APP_UPDATER_SCRIPT._pick_release([pending], true, "Android").is_empty(), "Drafts must be ignored even with prereleases enabled")
    pending.draft = false
    pending.assets.append(_asset("AetherKiri-1.2.8-android.apk", "https://example.com/legacy.apk"))
    android = APP_UPDATER_SCRIPT._pick_release(releases, false, "Android")
    _assert(android.get("android_download_url") == "https://dl.colorcard.cc/android/1.2.8/Aether-1.2.8-android.apk", "Prefer the Aether APK when both names exist")
    _assert(android.get("github_apk_url") == apk.browser_download_url, "A completed APK should become available on the next check")

func _assert(condition: bool, msg: String) -> void:
    if not condition:
        push_error("Assertion failed: " + msg)
        printerr("app_updater_test: FAIL - " + msg)
        failed = true

func _manifest_entry(version: String, prefix := "Aether") -> Dictionary:
    var base := APP_UPDATER_SCRIPT.GITHUB_REPO_RELEASES_PAGE + "/download/" + version + "/"
    var name := prefix + "-" + version + "-android.apk"
    return {
        "version": version,
        "tag": version,
        "channel": "prerelease" if version.contains("-") else "stable",
        "android": {"file": "android/%s/%s" % [version, name], "size_bytes": 1024, "github_url": base + name},
        "macos": {"github_url": base + "Aether-" + version + "-macos.zip"},
        "linux": {"github_url": base + "Aether-" + version + "-linux-x86_64.tar.gz"},
        "release_notes": "Notes " + version,
    }

func _test_manifest() -> void:
    var legacy := _manifest_entry("1.2.7", "AetherKiri")
    legacy.android.erase("github_url")
    legacy.erase("release_notes")
    legacy.erase("macos")
    var old := APP_UPDATER_SCRIPT._pick_manifest(legacy, false, "Android")
    _assert(old.get("android_download_url") == "https://dl.colorcard.cc/android/1.2.7/AetherKiri-1.2.7-android.apk", "Legacy APK names survive the migration")
    _assert(old.get("github_url") == APP_UPDATER_SCRIPT.GITHUB_REPO_RELEASES_PAGE + "/tag/1.2.7", "Legacy manifests keep a GitHub backup")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(legacy, true, "Android").is_empty(), "Consult GitHub for previews on legacy manifests")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(legacy, false, "macOS").is_empty(), "Missing desktop metadata triggers fallback")

    var manifest := _manifest_entry("1.2.8")
    manifest.schema_version = 2
    var stable_only: Dictionary = JSON.parse_string(JSON.stringify(manifest))
    _assert(APP_UPDATER_SCRIPT._pick_manifest(stable_only, false, "Android").get("latest_version") == "1.2.8", "A stable-first migration still serves stable users from R2")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(stable_only, true, "Android").is_empty(), "Schema 2 without a preview must consult GitHub for opted-in users")
    manifest.prerelease = _manifest_entry("1.2.9-alpha.10")
    manifest = JSON.parse_string(JSON.stringify(manifest))
    var stable := APP_UPDATER_SCRIPT._pick_manifest(manifest, false, "Android")
    var preview := APP_UPDATER_SCRIPT._pick_manifest(manifest, true, "Android")
    _assert(stable.get("latest_version") == "1.2.8", "Stable users ignore previews")
    _assert(preview.get("release_notes") == "Notes 1.2.9-alpha.10", "Preview notes follow the selected release")
    _assert(preview.get("github_apk_url") == manifest.prerelease.android.github_url, "Preserve the matching GitHub asset")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(manifest, true, "macOS").get("github_macos_url") == manifest.prerelease.macos.github_url, "Desktop releases include a macOS zip")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(manifest, true, "Linux").get("source") == "r2", "Linux checks R2 for a published archive")
    manifest.prerelease = _manifest_entry("1.2.8-rc.1")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(manifest, true, "Android") == stable, "Stable supersedes its release candidate")
    manifest.prerelease = null
    _assert(APP_UPDATER_SCRIPT._pick_manifest(manifest, true, "Android").is_empty(), "Invalid preview falls back")
    _assert(APP_UPDATER_SCRIPT._pick_manifest(manifest, false, "Android") == stable, "Invalid preview cannot hide stable updates")
    manifest.android.file = "android/1.2.7/Aether-1.2.7-android.apk"
    for invalid in [manifest, [], null, {}, {"version": "unknown"}, {"android": 1}, {"schema_version": 99}]:
        _assert(APP_UPDATER_SCRIPT._pick_manifest(invalid, false, "Android").is_empty(), "Malformed manifest triggers GitHub")
    _assert(APP_UPDATER_SCRIPT.auto_check_due(0, 100), "First launch checks")
    _assert(not APP_UPDATER_SCRIPT.auto_check_due(100, 86499), "Successful automatic checks are throttled")
    _assert(APP_UPDATER_SCRIPT.auto_check_due(100, 86500), "Check again after one day")
    _assert(APP_UPDATER_SCRIPT.auto_check_due(100, 99), "Clock rollback must not suppress checks")
