class_name AppUpdater
extends RefCounted

## AppUpdater
## Handles version checking and update flows for AetherKiri.
## Supports the R2 manifest, GitHub Releases and Apple App Store (iOS / macOS).

const GITHUB_RELEASES_URL := "https://api.github.com/repos/AetherKiri/Aether/releases?per_page=10"
const APPLE_APP_ID := "6796580469"
const APPLE_LOOKUP_URL := "https://itunes.apple.com/lookup?id=6796580469"
const APPLE_STORE_URL := "https://apps.apple.com/app/id6796580469"
const APPLE_TESTFLIGHT_URL := "itms-beta://"
const GITHUB_REPO_RELEASES_PAGE := "https://github.com/AetherKiri/Aether/releases"
const ANDROID_DOWNLOAD_BASE_URL := "https://dl.colorcard.cc"
const MANIFEST_URL := ANDROID_DOWNLOAD_BASE_URL + "/latest.json"
const AUTO_CHECK_INTERVAL := 24 * 60 * 60
const ANDROID_DOWNLOAD_MIN_VERSION := "1.1.2"

enum CheckStatus {
    SUCCESS_HAS_UPDATE,
    SUCCESS_NO_UPDATE,
    NETWORK_ERROR,
    PARSE_ERROR,
}

## Compares two version strings (e.g. "1.0.6" vs "1.0.5", "v1.2.0-alpha.1" vs "1.2.0").
## Returns:
##   1 if v1 > v2
##  -1 if v1 < v2
##   0 if v1 == v2
static func compare_versions(v1: String, v2: String) -> int:
    var p1 := _parse_version(v1)
    var p2 := _parse_version(v2)

    var core1: Array = p1.get("core", [])
    var core2: Array = p2.get("core", [])
    var max_len := maxi(core1.size(), core2.size())

    for i in range(max_len):
        var num1: int = core1[i] if i < core1.size() else 0
        var num2: int = core2[i] if i < core2.size() else 0
        if num1 > num2:
            return 1
        elif num1 < num2:
            return -1

    var pre1: String = p1.get("prerelease", "")
    var pre2: String = p2.get("prerelease", "")

    # A version without prerelease has higher precedence than with prerelease
    # (e.g. 1.0.0 > 1.0.0-alpha)
    if pre1.is_empty() and not pre2.is_empty():
        return 1
    elif not pre1.is_empty() and pre2.is_empty():
        return -1
    elif not pre1.is_empty() and not pre2.is_empty():
        return _compare_prereleases(pre1, pre2)

    return 0

static func _compare_prereleases(pre1: String, pre2: String) -> int:
    if pre1 == pre2:
        return 0
    var parts1 := pre1.split(".")
    var parts2 := pre2.split(".")
    var max_len := maxi(parts1.size(), parts2.size())

    for i in range(max_len):
        if i >= parts1.size():
            # Shorter prerelease has lower precedence
            return -1
        if i >= parts2.size():
            return 1

        var p1 := parts1[i]
        var p2 := parts2[i]
        if p1 == p2:
            continue

        var is_p1_num := p1.is_valid_int()
        var is_p2_num := p2.is_valid_int()

        if is_p1_num and is_p2_num:
            var n1 := p1.to_int()
            var n2 := p2.to_int()
            if n1 > n2:
                return 1
            elif n1 < n2:
                return -1
        elif is_p1_num and not is_p2_num:
            # Numeric identifiers have lower precedence than non-numeric
            return -1
        elif not is_p1_num and is_p2_num:
            return 1
        else:
            if p1 > p2:
                return 1
            elif p1 < p2:
                return -1

    return 0

## Returns true if currently running within an Apple Mac App Store build.
## Mac App Store applications have an embedded receipt file at Contents/_MASReceipt/receipt.
static func is_mac_app_store() -> bool:
    if OS.get_environment("AETHERKIRI_SIMULATE_APP_STORE") == "1":
        return true
    if OS.get_name() != "macOS":
        return false
    var exe_path := OS.get_executable_path()
    if exe_path.is_empty():
        return false
    # Executable is typically at <AppBundle>/Contents/MacOS/<Executable>
    var contents_dir := exe_path.get_base_dir().get_base_dir()
    var receipt_path := contents_dir.path_join("_MASReceipt").path_join("receipt")
    return FileAccess.file_exists(receipt_path)

## Returns true if the given version string has a pre-release identifier (e.g. "1.0.7-alpha.1").
static func is_prerelease(v: String) -> bool:
    var parsed := _parse_version(v)
    return not str(parsed.get("prerelease", "")).is_empty()

## Returns the Android APK URL on the Cloudflare R2 mirror. Releases older than
## the first mirrored version return an empty string so callers can fall back to
## the GitHub release asset.
static func android_download_url(version: String, apk_name: String = "") -> String:
    var clean := version.strip_edges().trim_prefix("v").trim_prefix("V")
    if clean.is_empty() or compare_versions(clean, ANDROID_DOWNLOAD_MIN_VERSION) < 0:
        return ""
    # Existing releases still use their original mirror keys.
    var prefix := "AetherKiri" if apk_name.begins_with("AetherKiri-") else "Aether"
    return "%s/android/%s/%s-%s-android.apk" % [ANDROID_DOWNLOAD_BASE_URL, clean, prefix, clean]

## Decides which URL to use after probing the mirror. A 2xx/3xx response keeps
## the mirror; redirects are followed by HTTPRequest, so the final code is used.
## Missing, failed, or timed-out probes fall back to the GitHub asset.
static func _download_url_after_probe(
    mirror_url: String,
    fallback_url: String,
    probe_result: int,
    response_code: int
) -> String:
    if mirror_url.is_empty():
        return fallback_url
    if probe_result == HTTPRequest.RESULT_SUCCESS and response_code >= 200 and response_code < 400:
        return mirror_url
    return fallback_url

## Probes the mirror with a short HEAD request before opening a browser, so a
## missing or not-yet-published R2 object falls back to the GitHub asset.
## callback signature: func(url: String)
static func resolve_download_url(
    node: Node,
    mirror_url: String,
    fallback_url: String,
    callback: Callable
) -> void:
    if mirror_url.is_empty() or not is_instance_valid(node):
        callback.call(fallback_url)
        return

    var finished := [false]
    var finish := func(url: String):
        if finished[0]:
            return
        finished[0] = true
        callback.call(url)

    var req := HTTPRequest.new()
    req.timeout = 4.0
    node.add_child(req)
    req.request_completed.connect(func(result: int, response_code: int, _headers: PackedStringArray, _body: PackedByteArray):
        req.queue_free()
        finish.call(_download_url_after_probe(mirror_url, fallback_url, result, response_code))
    )

    var err := req.request(
        mirror_url,
        PackedStringArray(["User-Agent: AetherKiri-Updater"]),
        HTTPClient.METHOD_HEAD
    )
    if err != OK:
        req.queue_free()
        finish.call(fallback_url)

## Returns true if running an Apple TestFlight (iOS or macOS TestFlight) build.
static func is_apple_testflight(current_version: String) -> bool:
    if OS.get_environment("AETHERKIRI_SIMULATE_TESTFLIGHT") == "1":
        return true
    if not is_prerelease(current_version):
        return false
    if OS.get_name() == "iOS":
        return true
    if OS.get_name() == "macOS" and is_mac_app_store():
        return true
    return false

static func is_ios_testflight(current_version: String) -> bool:
    return is_apple_testflight(current_version)

static func _parse_version(v: String) -> Dictionary:
    var clean := v.strip_edges().trim_prefix("v").trim_prefix("V")
    clean = clean.get_slice("+", 0)
    var prerelease := ""
    var dash_idx := clean.find("-")
    if dash_idx != -1:
        prerelease = clean.substr(dash_idx + 1)
        clean = clean.substr(0, dash_idx)

    var parts := clean.split(".")
    var core: Array[int] = []
    for part in parts:
        core.append(part.to_int())

    return {
        "core": core,
        "prerelease": prerelease,
    }

## Converts common Markdown release notes syntax to Godot BBCode.
static func markdown_to_bbcode(md: String) -> String:
    if md.is_empty():
        return ""

    var lines := md.split("\n")
    var out_lines: PackedStringArray = []
    var in_code_block := false

    for line in lines:
        var raw_line := line.strip_edges(false, true) # strip right trailing spaces

        # Strip HTML comments like <!-- ... -->
        var comment_start := raw_line.find("<!--")
        var comment_end := raw_line.find("-->")
        if comment_start != -1 and comment_end != -1 and comment_end > comment_start:
            raw_line = raw_line.substr(0, comment_start) + raw_line.substr(comment_end + 3)
            raw_line = raw_line.strip_edges()
            if raw_line.is_empty():
                continue

        # Code block fence
        if raw_line.begins_with("```"):
            if in_code_block:
                out_lines.append("[/code]")
                in_code_block = false
            else:
                out_lines.append("[code]")
                in_code_block = true
            continue

        if in_code_block:
            out_lines.append(raw_line)
            continue

        var trimmed := raw_line.strip_edges()

        # Headings: ### Header -> [b]Header[/b]
        if trimmed.begins_with("### "):
            var h := _format_inline_markdown(trimmed.substr(4).strip_edges())
            out_lines.append("[font_size=13][b]%s[/b][/font_size]" % h)
            continue
        elif trimmed.begins_with("## "):
            var h := _format_inline_markdown(trimmed.substr(3).strip_edges())
            out_lines.append("[font_size=14][b]%s[/b][/font_size]" % h)
            continue
        elif trimmed.begins_with("# "):
            var h := _format_inline_markdown(trimmed.substr(2).strip_edges())
            out_lines.append("[font_size=15][b]%s[/b][/font_size]" % h)
            continue

        # List items: * item or - item
        if trimmed.begins_with("* ") or trimmed.begins_with("- "):
            var item_text := _format_inline_markdown(trimmed.substr(2).strip_edges())
            out_lines.append("  • %s" % item_text)
            continue

        # Regular paragraph line
        out_lines.append(_format_inline_markdown(raw_line))

    return "\n".join(out_lines)

static func _format_inline_markdown(text: String) -> String:
    var res := text

    # Regex for links: [text](url) -> [url=url]text[/url]
    var link_regex := RegEx.new()
    link_regex.compile("\\[([^\\]]+)\\]\\(([^\\)]+)\\)")
    res = link_regex.sub(res, "[url=$2]$1[/url]", true)

    # Bold: **text** -> [b]text[/b]
    var bold_regex := RegEx.new()
    bold_regex.compile("\\*\\*([^*]+)\\*\\*")
    res = bold_regex.sub(res, "[b]$1[/b]", true)

    # Inline code: `text` -> [code]$1[/code]
    var code_regex := RegEx.new()
    code_regex.compile("`([^`]+)`")
    res = code_regex.sub(res, "[code]$1[/code]", true)

    # Mentions: @username -> [b]@username[/b]
    var user_regex := RegEx.new()
    user_regex.compile("(^|\\s)@([a-zA-Z0-9_-]+)")
    res = user_regex.sub(res, "$1[b]@$2[/b]", true)

    return res

## Checks for update asynchronously using an HTTPRequest node added to caller's tree.
## callback signature: func(status: int, info: Dictionary)
## info contains:
##   "current_version": String
##   "latest_version": String
##   "tag_name": String
##   "github_url": String
##   "github_apk_url": String
##   "github_macos_url": String
##   "android_download_url": String
##   "app_store_url": String
##   "is_app_store": bool
##   "is_prerelease": bool
##   "source": String
static func check_for_updates(
    node: Node,
    current_version: String,
    is_app_store: bool,
    include_prerelease: bool,
    callback: Callable
) -> void:
    if not is_instance_valid(node):
        callback.call(CheckStatus.NETWORK_ERROR, {})
        return

    # On Apple platforms, TestFlight / alpha builds do not check App Store because TestFlight manages updates natively
    if is_apple_testflight(current_version):
        callback.call(CheckStatus.SUCCESS_NO_UPDATE, {
            "current_version": current_version,
            "is_testflight": true,
            "is_app_store": true,
            "is_prerelease": true,
            "source": "testflight",
        })
        return

    if is_app_store:
        var req := HTTPRequest.new()
        req.timeout = 10.0
        node.add_child(req)
        _check_app_store(req, current_version, callback)
    else:
        _check_manifest(node, current_version, include_prerelease, callback)

static func auto_check_due(last_check_or_snooze: int, now: int) -> bool:
    return last_check_or_snooze <= 0 or now < last_check_or_snooze or now - last_check_or_snooze >= AUTO_CHECK_INTERVAL

static func _check_manifest(
    node: Node, current_version: String, include_prerelease: bool, callback: Callable
) -> void:
    var req := HTTPRequest.new()
    req.timeout = 3.0
    node.add_child(req)
    var fallback := func():
        var github := HTTPRequest.new()
        github.timeout = 5.0
        node.add_child(github)
        _check_github(github, current_version, include_prerelease, callback)

    req.request_completed.connect(func(result: int, code: int, _headers: PackedStringArray, body: PackedByteArray):
        req.queue_free()
        var json := JSON.new()
        if result == HTTPRequest.RESULT_SUCCESS and code == 200 and json.parse(body.get_string_from_utf8()) == OK:
            var info := _pick_manifest(json.data, include_prerelease, OS.get_name())
            if not info.is_empty():
                _finish_check(info, current_version, callback)
                return
        fallback.call()
    )
    if req.request(MANIFEST_URL, PackedStringArray(["User-Agent: AetherKiri-Updater"])) != OK:
        req.queue_free()
        fallback.call()

# Stable fields stay at the root so a pre-migration Android manifest still works.
static func _pick_manifest(data: Variant, include_prerelease: bool, platform: String) -> Dictionary:
    if not (data is Dictionary):
        return {}
    # Godot parses JSON numbers as floats.
    var schema: Variant = data.get("schema_version", 1)
    if not (schema is float or schema is int) or (schema != 1 and schema != 2):
        return {}
    var entry: Dictionary = data
    var preview := false
    if include_prerelease:
        if schema == 1 and not data.has("prerelease"):
            # Legacy manifests cannot tell a beta user whether a newer preview exists.
            return {}
        if data.has("prerelease"):
            if not (data.prerelease is Dictionary) or not _valid_manifest_version(data.prerelease, true):
                return {}
            if not data.has("version") or compare_versions(data.prerelease.version, str(data.version)) > 0:
                entry = data.prerelease
                preview = true
    if not _valid_manifest_version(entry, preview):
        return {}

    var version: String = entry.version
    var tag := str(entry.get("tag", version))
    var package: Variant = entry.get(platform.to_lower())
    if not (package is Dictionary):
        return {}
    var github := str(package.get("github_url", ""))
    var download_prefix := GITHUB_REPO_RELEASES_PAGE + "/download/" + tag + "/"
    if not github.is_empty() and not github.begins_with(download_prefix):
        return {}
    var mirror := ""
    if platform == "Android":
        var file := str(package.get("file", ""))
        var size: Variant = package.get("size_bytes")
        if not (size is int or size is float) or size <= 0:
            return {}
        mirror = android_download_url(version, file.get_file())
        if mirror.is_empty() or mirror != ANDROID_DOWNLOAD_BASE_URL + "/" + file:
            return {}
    elif platform == "macOS":
        if not github.ends_with("-macos.zip") and not github.ends_with(".dmg"):
            return {}
    elif platform != "Linux" or not github.ends_with("-linux-x86_64.tar.gz"):
        return {}

    return {
        "latest_version": version,
        "tag_name": tag,
        "release_notes": str(entry.get("release_notes", "")),
        "github_url": GITHUB_REPO_RELEASES_PAGE + "/tag/" + tag,
        "github_apk_url": github if platform == "Android" else "",
        "github_macos_url": github if platform == "macOS" else "",
        "android_download_url": mirror,
        "is_app_store": false,
        "is_prerelease": preview,
        "source": "r2",
    }

static func _valid_manifest_version(entry: Dictionary, preview: bool) -> bool:
    var version := str(entry.get("version", ""))
    var pattern := RegEx.create_from_string(r"^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$")
    return entry.get("version") is String and pattern.search(version) != null \
        and is_prerelease(version) == preview \
        and entry.get("channel", "stable") == ("prerelease" if preview else "stable") \
        and entry.get("tag", version) in [version, "v" + version, "V" + version]

static func _check_app_store(req: HTTPRequest, current_version: String, callback: Callable) -> void:
    req.request_completed.connect(func(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray):
        req.queue_free()
        if result != HTTPRequest.RESULT_SUCCESS or response_code != 200:
            callback.call(CheckStatus.NETWORK_ERROR, {"error_code": response_code})
            return

        var json = JSON.new()
        if json.parse(body.get_string_from_utf8()) != OK:
            callback.call(CheckStatus.PARSE_ERROR, {})
            return

        var data = json.get_data()
        if not (data is Dictionary) or not data.has("results") or not (data["results"] is Array):
            callback.call(CheckStatus.PARSE_ERROR, {})
            return
        if data["results"].is_empty():
            callback.call(CheckStatus.SUCCESS_NO_UPDATE, {})
            return
        if not (data["results"][0] is Dictionary):
            callback.call(CheckStatus.PARSE_ERROR, {})
            return

        var app_info: Dictionary = data["results"][0]
        var store_version: String = str(app_info.get("version", ""))
        var release_notes: String = str(app_info.get("releaseNotes", ""))
        var track_view_url: String = str(app_info.get("trackViewUrl", APPLE_STORE_URL))

        var info := {
            "current_version": current_version,
            "latest_version": store_version,
            "release_notes": release_notes,
            "app_store_url": track_view_url,
            "is_app_store": true,
            "is_prerelease": false,
            "source": "app_store",
        }

        if compare_versions(store_version, current_version) > 0:
            callback.call(CheckStatus.SUCCESS_HAS_UPDATE, info)
        else:
            callback.call(CheckStatus.SUCCESS_NO_UPDATE, info)
    )

    var headers := PackedStringArray(["User-Agent: AetherKiri-Updater"])
    var err := req.request(APPLE_LOOKUP_URL, headers)
    if err != OK:
        req.queue_free()
        callback.call(CheckStatus.NETWORK_ERROR, {"error": err})

static func _check_github(
    req: HTTPRequest,
    current_version: String,
    include_prerelease: bool,
    callback: Callable
) -> void:
    req.request_completed.connect(func(result: int, response_code: int, _headers: PackedStringArray, body: PackedByteArray):
        req.queue_free()
        if result != HTTPRequest.RESULT_SUCCESS or response_code != 200:
            callback.call(CheckStatus.NETWORK_ERROR, {"error_code": response_code})
            return

        var json = JSON.new()
        if json.parse(body.get_string_from_utf8()) != OK or not (json.data is Array):
            callback.call(CheckStatus.PARSE_ERROR, {})
            return

        _finish_with_release_data(json.get_data(), current_version, include_prerelease, OS.get_name(), callback)
    )

    var headers := PackedStringArray(["User-Agent: AetherKiri-Updater"])
    var err := req.request(GITHUB_RELEASES_URL, headers)
    if err != OK:
        req.queue_free()
        callback.call(CheckStatus.NETWORK_ERROR, {"error": err})

# A release can be public for hours before CI uploads the packages. Only use
# URLs from completed uploads, including the GitHub fallback for the R2 mirror.
static func _github_downloads(release: Dictionary) -> Dictionary:
    var downloads := {}
    if not (release.get("assets") is Array):
        return downloads
    for asset in release["assets"]:
        if not (asset is Dictionary) or asset.get("state") != "uploaded":
            continue
        var size = asset.get("size")
        if not (size is int or size is float) or size <= 0:
            continue
        var url := str(asset.get("browser_download_url", "")).strip_edges()
        if not url.begins_with("https://"):
            continue
        var filename := str(asset.get("name", ""))
        if filename.ends_with(".apk"):
            if downloads.has("Android") and not filename.begins_with("Aether-"):
                continue
            downloads["Android"] = url
            downloads["apk_name"] = filename
        elif (filename.ends_with("-macos.zip") or filename.ends_with(".dmg")) and not filename.contains("app-store"):
            downloads["macOS"] = url
        elif filename.ends_with("-linux-x86_64.tar.gz"):
            downloads["Linux"] = url
    return downloads

static func _pick_release(releases: Array, include_prerelease: bool, platform: String) -> Dictionary:
    var best := {}
    for item in releases:
        if not (item is Dictionary) or item.get("draft", false):
            continue
        var is_pre := bool(item.get("prerelease", false))
        if not include_prerelease and is_pre:
            continue
        var tag_name := str(item.get("tag_name", "")).strip_edges()
        var latest_ver := tag_name.trim_prefix("v").trim_prefix("V")
        if latest_ver.is_empty():
            continue

        var downloads := _github_downloads(item)
        if downloads.is_empty() or (platform in ["Android", "macOS", "Linux"] and not downloads.has(platform)):
            continue

        if not best.is_empty() and compare_versions(latest_ver, best.latest_version) <= 0:
            continue
        var html_url := str(item.get("html_url", ""))
        best = {
            "latest_version": latest_ver,
            "tag_name": tag_name,
            "release_notes": str(item.get("body", "")),
            "github_url": html_url if not html_url.is_empty() else GITHUB_REPO_RELEASES_PAGE + "/tag/" + tag_name,
            "github_apk_url": downloads.get("Android", ""),
            "github_macos_url": downloads.get("macOS", ""),
            "android_download_url": android_download_url(latest_ver, downloads["apk_name"]) if downloads.has("Android") else "",
            "is_app_store": false,
            "is_prerelease": is_pre,
            "source": "github",
        }
    return best

static func _finish_with_release_data(
    data: Variant,
    current_version: String,
    include_prerelease: bool,
    platform: String,
    callback: Callable
) -> void:
    var releases: Array = data if data is Array else [data]
    _finish_check(_pick_release(releases, include_prerelease, platform), current_version, callback)

static func _finish_check(info: Dictionary, current_version: String, callback: Callable) -> void:
    if info.is_empty():
        callback.call(CheckStatus.SUCCESS_NO_UPDATE, {})
        return

    info["current_version"] = current_version
    if compare_versions(info["latest_version"], current_version) > 0:
        callback.call(CheckStatus.SUCCESS_HAS_UPDATE, info)
    else:
        callback.call(CheckStatus.SUCCESS_NO_UPDATE, info)
