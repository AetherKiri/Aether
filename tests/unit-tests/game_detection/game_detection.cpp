#include "aether/game_detection.h"
#include "aether/native_host/launch_router.h"
#include "engine_runtime_provider.h"

#include <catch2/catch_test_macros.hpp>
#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>

namespace {

namespace detection = aether::game_detection;
namespace fs = std::filesystem;

struct TestDirectory {
    const fs::path root = fs::temp_directory_path() /
        ("aether-detection-" + std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));

    TestDirectory() { REQUIRE(fs::create_directory(root)); }
    ~TestDirectory() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

struct TestProbe {
    std::string path;
    int32_t score;
};

engine_runtime_provider_v1_t TestProvider(const char *id, TestProbe &probe) {
    engine_runtime_provider_v1_t provider{};
    provider.struct_size = sizeof(provider);
    provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    provider.runtime_id_utf8 = id;
    provider.provider_user_data = &probe;
    provider.probe = [](void *data, const char *path) {
        const auto &fixture = *static_cast<TestProbe *>(data);
        return fixture.path == path ? fixture.score : 0;
    };
    // Detection never starts a session.
    provider.create = [](void *, const engine_runtime_host_v1_t *, const engine_create_desc_t *, void **) {
        return ENGINE_RESULT_INVALID_STATE;
    };
    provider.destroy = [](void *) {};
    provider.open_game = [](void *, const char *, const char *) { return ENGINE_RESULT_INVALID_STATE; };
    provider.tick = [](void *, uint32_t) { return ENGINE_RESULT_INVALID_STATE; };
    return provider;
}

} // namespace

TEST_CASE("LiveMaker needs a bounded VF directory and ignores save files and loose patch scripts") {
    TestDirectory dir;
    const auto game = dir.root / "Novel.EXE";
    auto detect = [&] { return detection::DetectGame(dir.root.u8string()).engine; };
    const std::string vf = std::string("vf", 2) + std::string("\x66\0\0\0\1\0\0\0", 8) + std::string(28, '\0');
    std::ofstream(dir.root / "SAVE.DAT", std::ios::binary) << vf;
    std::ofstream(dir.root / "INSTALL.DAT", std::ios::binary) << vf;
    std::ofstream(dir.root / "patch.lsb") << "patch";
    CHECK(detect() == "kirikiri");
    std::ofstream(game, std::ios::binary) << "MZ" << vf << std::string("\xff\xff\xff\xfflv", 6);
    CHECK(detect() == "kirikiri");
    std::ofstream(game, std::ios::binary) << "MZ" << vf << std::string("\2\0\0\0lv", 6);
    auto result = detection::DetectGame(game.u8string());
    CHECK(result.engine == "livemaker");
    CHECK(result.signals == std::vector<std::string>{"livemaker-vf"});
    CHECK(result.launch_file.empty());
    fs::remove(game);
    std::ofstream(dir.root / "Game.ext", std::ios::binary) << vf;
    CHECK(detect() == "livemaker");
}

TEST_CASE("Native detection matches the legacy provider routing matrix") {
    std::ifstream matrix(AETHER_DETECTION_PROBE_CASES);
    REQUIRE(matrix.good());
    const auto cases = nlohmann::json::parse(matrix);
    for (const auto &test : cases) {
        CAPTURE(test["name"]);
        detection::Result result;
        result.engine = test.value("direct", "kirikiri");
        result.launch_file = "recorded.xp3";
        int calls = 0;
        detection::ApplyProviderProbes(result, "/probe-root", [&](const char *id, const char *root) {
            CHECK(std::string_view(root) == "/probe-root");
            ++calls;
            return test["scores"].value(id, -1);
        });
        CHECK(result.engine == test["engine"]);
        CHECK(result.provider_score == test["score"]);
        const bool visualarts = result.engine == "avg32" || result.engine == "reallive" ||
                                result.engine == "uk2";
        CHECK(result.launch_file == (visualarts || result.engine == "luca" ? "" : "recorded.xp3"));
        if (test.contains("direct") && test["direct"] != "siglus" && test["direct"] != "kirikiri") {
            CHECK(calls == (test["direct"] == "n2system" && result.engine != "luca" ? 2 : 1));
        }
    }
}

TEST_CASE("Luca library and launch probes use the chosen directory, not an old launcher") {
    using namespace aether::native_host;
    TestDirectory install;
    const auto base = install.root / "base";
    REQUIRE(fs::create_directories(base / "files"));
    std::ofstream(install.root / "aether-n2system.json") << "{}";
    const auto &files = detection::DiskFiles();
    LaunchCapabilities capabilities{{"luca"}, {}, {}, true};
    for (const auto &directory : {install.root, base}) {
        const auto root = directory.generic_u8string();
        CAPTURE(root);
        std::ofstream(directory / "Game.exe") << "MZ";
        std::ofstream(directory / "README.md") << "title=Fixture";
        const auto inspect = [&](const std::string &path) {
            auto result = detection::Inspect(files, path);
            detection::ApplyProviderProbes(result, result.root, [&](const char *id, const char *candidate) {
                return std::string_view(id) == "luca" && candidate == root ? 980 : 0;
            });
            return result;
        };
        const auto metadata = inspect((directory / "Game.exe").generic_u8string());
        CHECK(metadata.engine == "luca");
        CHECK(metadata.launch_file.empty());
        CHECK(metadata.signals == std::vector<std::string>{"luca-script-index", "content:README.md"});
        const LaunchEnvironment environment{files, capabilities, inspect, {}, {}};
        LaunchRequest request{LaunchSource::Library, root, "old/missing.exe", "章_01"};
        const auto route = ResolveLaunch(environment, request);
        CHECK(route.provider == ProviderStatus::Registered);
        CHECK(route.engine_option == "luca");
        CHECK(route.entry == root);
        CHECK(route.startup_script == "章_01");
    }
}

TEST_CASE("Artemis with an EVB translation and no real XP3 opens as a directory") {
    TestDirectory dir;
    std::ofstream(dir.root / "root.pfs", std::ios::binary) << "pf8";
    const auto patch = dir.root / "Localized.XP3";
    std::ofstream(patch, std::ios::binary).write("EVB\0", 4);
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "artemis");
    CHECK(detection::DetectGame(patch.u8string()).engine == "artemis");
    std::ofstream(dir.root / "data.xp3", std::ios::binary) << "XP3";
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "kirikiri");
}

TEST_CASE("ShiinaRio detection matches WARC archives with engine INI headers") {
    TestDirectory dir;
    std::ofstream(dir.root / "RIO.INI", std::ios::binary)
        << "; comment\r\n[\x92\xc5\x96\xbc\x97\xa2\x8f\x8f v2.47]\r\nScn=autoexec.scn\r\n";
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "kirikiri");

    std::ofstream(dir.root / "data.war", std::ios::binary).write("NOTWARC!", 8);
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "kirikiri");

    std::ofstream(dir.root / "data.war", std::ios::binary).write("WARC 1.7\0\0\0\0\0\0\0\0", 16);
    std::ofstream(dir.root / "game.exe", std::ios::binary) << "MZ";
    auto result = detection::DetectGame(dir.root.u8string());
    CHECK(result.engine == "shiinario");
    CHECK(result.signals == std::vector<std::string>{"shiinario-rio-ini-warc"});
    CHECK(detection::DetectGame((dir.root / "game.exe").u8string()).engine == "shiinario");

    fs::remove(dir.root / "RIO.INI");
    std::ofstream(dir.root / "CCH.ini", std::ios::binary) << "[Rio Shiina v2.37]\r\n";
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "shiinario");

    fs::remove(dir.root / "CCH.ini");
    std::ofstream(dir.root / "RIO.INI", std::ios::binary)
        << "\xef\xbb\xbf[\xe6\xa4\x8e\xe5\x90\x8d\xe9\x87\x8c\xe7\xb7\x92 v2.49]\n";
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "shiinario");

    std::ofstream(dir.root / "RIO.INI", std::ios::binary) << "[Unrelated]\n";
    CHECK(detection::DetectGame(dir.root.u8string()).engine == "kirikiri");
}

TEST_CASE("Directory detection excludes game and localization uninstallers from launch hints") {
    TestDirectory dir;
    for (const auto *name : {"PatchUninstaller.exe", "UnInstaller.exe", "unins000.exe"})
        std::ofstream(dir.root / name) << "utility";
    CHECK(detection::DetectGame(dir.root.u8string()).launch_file.empty());
    std::ofstream(dir.root / "Game.exe") << "game";
    CHECK(detection::DetectGame(dir.root.u8string()).launch_file == "Game.exe");
}

TEST_CASE("Standalone detection can inspect a path and reuse registered Provider probes") {
    TestDirectory directory;
    auto result = detection::DetectGame(directory.root.u8string());
    CHECK(result.engine == "kirikiri");
    CHECK(result.provider_score == 0);
    CHECK(result.signals == std::vector<std::string>{"kirikiri-xp3-or-default"});

    static TestProbe escude_probe, wa2_probe;
    escude_probe = {directory.root.u8string(), 89};
    wa2_probe = {directory.root.u8string(), 1};
    static const auto escude = TestProvider("escude", escude_probe);
    static const auto wa2 = TestProvider("wa2", wa2_probe);
    REQUIRE(engine_register_runtime_provider(&escude) == ENGINE_RESULT_OK);
    REQUIRE(engine_register_runtime_provider(&wa2) == ENGINE_RESULT_OK);

    result = detection::DetectGame(directory.root.u8string());
    CHECK(result.engine == "wa2");
    CHECK(result.provider_score == 1);
    escude_probe.score = 90;
    result = detection::DetectGame(directory.root.u8string());
    CHECK(result.engine == "escude");
    CHECK(result.provider_score == 90);

    const auto script = directory.root / "0.txt";
    std::ofstream(script) << "*define\ngame\n*start\nend\n";
    result = detection::DetectGame(script.u8string());
    CHECK(result.engine == "onscripter");
    CHECK(result.provider_score == 0);
    CHECK(result.root == directory.root.u8string());
}

TEST_CASE("Unity library entries route to the data directory selected by the executable") {
    using namespace aether::native_host;
    TestDirectory temp;
    for (const char *name : {"First", "Second"}) {
        const auto data = temp.root / (std::string(name) + "_Data");
        fs::create_directories(data / "Managed");
        std::ofstream(data / "data.unity3d", std::ios::binary).write("UnityFS\0", 8);
        std::ofstream(data / "Managed/Assembly-CSharp.dll").put(0);
        std::ofstream(temp.root / (std::string(name) + ".exe")).put(0);
    }
    LaunchCapabilities capabilities;
    capabilities.dedicated_players = {"unity"};
    const LaunchEnvironment environment{detection::DiskFiles(), capabilities, {}, {}, {}};
    LaunchRequest request;
    request.path = (temp.root / "Second.exe").string();
    auto route = ResolveLaunch(environment, request);
    CHECK(route.host == LaunchHost::Dedicated);
    CHECK(route.player == "unity");
    CHECK(route.entry == "Second_Data");
    capabilities.dedicated_players.clear();
    CHECK(ResolveLaunch(environment, request).reason == LaunchReason::PlayerUnavailable);
}

TEST_CASE("Unity folder selection finds a single nested installed player") {
    using namespace aether::game_detection;
    TestDirectory directory;
    const auto game = directory.root / "Game";
    const auto make_player = [](const fs::path &data) {
        fs::create_directories(data / "il2cpp_data/Metadata");
        std::ofstream(data / "il2cpp_data/Metadata/global-metadata.dat").put(0);
        std::ofstream(data / "data.unity3d", std::ios::binary).write("UnityFS\0", 8);
    };
    make_player(game / "Product" / "Player_Data");
    const auto root = directory.root.string();
    CHECK(UnityDirectory(DiskFiles(), root, root) == "Game/Product/Player_Data");
    CHECK(UnityDirectory(DiskFiles(), root, root + "/Launcher.exe").empty());
    make_player(game / "Other" / "Player_Data");
    CHECK(UnityDirectory(DiskFiles(), root, root).empty());
}

TEST_CASE("Godot uses the selected game pack and ignores unrelated PCK formats") {
    TestDirectory directory;
    const auto write = [&](std::string name, const std::string &data) {
        std::ofstream(directory.root / name, std::ios::binary) << data;
    };
    write("audio.pck", "AKPK" + std::string(96, ' '));
    write("truncated.pck", "GDPC");
    CHECK(detection::DetectGame(directory.root.u8string()).engine != "godot");
    const auto game = "GDPC" + std::string(96, '\0');
    write("DLC.pck", game);
    write("Game.PCK", game);
    write("Game.exe", "");
    auto result = detection::DetectGame(directory.root.u8string());
    CHECK(result.engine == "godot");
    CHECK(result.launch_file == "Game.PCK");
    CHECK(detection::DetectGame((directory.root / "DLC.pck").u8string()).launch_file == "DLC.pck");

    using namespace aether::native_host;
    LaunchCapabilities capabilities;
    LaunchEnvironment environment{detection::DiskFiles(), capabilities, {}, {}, {}};
    LaunchRequest request;
    request.path = directory.root.u8string();
    CHECK(ResolveLaunch(environment, request).reason == LaunchReason::PlayerUnavailable);
    capabilities.dedicated_players.emplace_back("godot");
    auto route = ResolveLaunch(environment, request);
    CHECK(route.host == LaunchHost::Dedicated);
    CHECK(route.player == "godot");
    CHECK(route.entry == "Game.PCK");
    request.selected_file = "DLC.pck";
    CHECK(ResolveLaunch(environment, request).entry == "DLC.pck");
    request.path = (directory.root / "Game.PCK").u8string();
    CHECK(ResolveLaunch(environment, request).entry == "Game.PCK");
}

TEST_CASE("RPA-R.A routes to Ren'Py even with a previously selected executable") {
    using namespace aether::native_host;
    TestDirectory directory;
    const auto root = directory.root.u8string();
    REQUIRE(fs::create_directory(directory.root / "game"));
    std::ofstream(directory.root / "Game.exe") << "MZ";
    const auto archive = directory.root / "game" / "story.rpa";
    std::ofstream(archive) << "RPA-R.AX";
    CHECK(detection::DetectGame(root).engine == "kirikiri");
    std::ofstream(archive) << "RPA-R.A ";
    CHECK(detection::DetectGame(root).renpy_directory == "game");
    LaunchCapabilities capabilities;
    capabilities.dedicated_players.emplace_back("renpy");
    const LaunchEnvironment environment{detection::DiskFiles(), capabilities, {}, {}, {}};
    const auto route = ResolveLaunch(environment, {LaunchSource::Library, root, "Game.exe"});
    CHECK(route.host == LaunchHost::Dedicated);
    CHECK(route.player == "renpy");
    CHECK(route.entry == "game");
}

TEST_CASE("Launch routing requires evidence before falling back to KiriKiri") {
    using namespace aether::native_host;
    TestDirectory directory;
    const auto root = directory.root.u8string();
    const auto executable = directory.root / "Game.exe";
    const auto &files = detection::DiskFiles();
    LaunchCapabilities capabilities{{}, {}, {}, true};
    const LaunchEnvironment environment{files, capabilities, [&](const std::string &path) {
        return detection::Inspect(files, path);
    }, {}, {}};
    LaunchRequest request{LaunchSource::Library, root, "Game.exe"};
    std::ofstream(executable, std::ios::binary) << "MZ ordinary Windows launcher";

    for (const auto source : {LaunchSource::Library, LaunchSource::Direct, LaunchSource::Probe}) {
        request.source = source;
        request.path = source == LaunchSource::Library ? root : executable.u8string();
        const auto route = ResolveLaunch(environment, request);
        CHECK(route.host == LaunchHost::None);
        CHECK(route.reason == LaunchReason::UnsupportedGame);
    }

    SECTION("XP3 bound to the selected executable") {
        std::ofstream(executable, std::ios::binary) << "MZ" << std::string(14, '\0') << "XP3\r\n \n\x1a\x8b\x67\x01";
    }
    SECTION("Loose project under data") {
        REQUIRE(fs::create_directory(directory.root / "data"));
        std::ofstream(directory.root / "data" / "startup.tjs") << "// KiriKiri";
        request.path = root;
    }
    SECTION("XP3 with a custom extension") {
        std::ofstream(directory.root / "data.bin", std::ios::binary) << "XP3\r\n \n\x1a\x8b\x67\x01";
        request.path = root;
    }
    SECTION("Provider eligible for automatic dispatch") {
        static TestProbe probe;
        probe = {executable.u8string(), 1};
        static const auto provider = TestProvider("auto-only", probe);
        REQUIRE(engine_register_runtime_provider(&provider) == ENGINE_RESULT_OK);
        capabilities.providers = {"auto-only"};
    }

    const auto route = ResolveLaunch(environment, request);
    CHECK(route.host == LaunchHost::Legacy);
    CHECK(route.engine_option == "auto");
}

TEST_CASE("Unity folder selection unwraps a single archived player without guessing among siblings") {
    using namespace aether::game_detection;
    TestDirectory dir;
    const auto wrap = dir.root / "Player's Room";
    const auto game = wrap / "Player's Room";
    const auto data = game / "Player_Data";
    fs::create_directories(data / "il2cpp_data/Metadata");
    std::ofstream(data / "il2cpp_data/Metadata/global-metadata.dat").put(0);
    std::ofstream(data / "data.unity3d", std::ios::binary).write("UnityFS\0", 8);
    std::ofstream(game / "Player.exe").put(0);
    fs::create_directory(dir.root / "__MACOSX");
    fs::create_directories(wrap / "savedata/unity");
    const auto root = dir.root.string();
    CHECK(UnityDirectory(DiskFiles(), root, root) == "Player's Room/Player's Room/Player_Data");
    CHECK(UnityDirectory(DiskFiles(), wrap.string(), wrap.string()) == "Player's Room/Player_Data");
    CHECK(UnityDirectory(DiskFiles(), root, root + "/Other.exe").empty());
    fs::create_directory(dir.root / "Other");
    CHECK(UnityDirectory(DiskFiles(), root, root).empty());
}
