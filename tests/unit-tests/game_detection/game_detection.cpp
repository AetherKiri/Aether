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
        CHECK(result.launch_file == (visualarts ? "" : "recorded.xp3"));
        if (test.contains("direct") && test["direct"] != "siglus" && test["direct"] != "kirikiri") {
            CHECK(calls == 1);
        }
    }
}

TEST_CASE("VisualArts scenario probes supersede ambiguous markers and preserve content hints") {
    for (const auto *fallback : {"siglus", "kirikiri"}) {
        CAPTURE(fallback);
        detection::Result result;
        result.engine = fallback;
        result.launch_file = "recorded.xp3";
        result.signals = {result.engine == "siglus" ? "siglus-marker" : "kirikiri-xp3-or-default",
                          "content:README.md"};
        std::vector<std::string> probes;
        detection::ApplyProviderProbes(result, "/virtual game", [&](const char *id, const char *root) {
            CHECK(std::string_view(root) == "/virtual game");
            probes.emplace_back(id);
            return std::string_view(id) == "avg32" ? 0 : 95;
        });
        CHECK(probes == std::vector<std::string>{"qlie", "avg32", "reallive"});
        CHECK(result.engine == "reallive");
        CHECK(result.provider_score == 95);
        CHECK(result.launch_file.empty());
        CHECK(result.signals == std::vector<std::string>{"content:README.md", "visualarts-scenario"});
    }
}

TEST_CASE("Localized Siglus package names retain Siglus without a legacy scenario") {
    const TestDirectory directory;
    for (const auto *marker : {"GameexeZH.dat", "SceneZH.pck"}) {
        const auto content = directory.root / marker;
        std::ofstream(content) << "localized";
        auto metadata = detection::Inspect(detection::DiskFiles(), directory.root.u8string());
        CHECK(metadata.engine == "siglus");
        CHECK(metadata.signals == std::vector<std::string>{"siglus-marker"});
        detection::ApplyProviderProbes(metadata, metadata.root, [](const char *, const char *) { return 0; });
        CHECK(metadata.engine == "siglus");
        CHECK(metadata.provider_score == 0);
        REQUIRE(fs::remove(content));
    }
}

TEST_CASE("CMVS recognizes canonical CVNS PSS0 alongside legacy PS2A") {
    using namespace aether::native_host;
    const TestDirectory directory;
    const auto pack = directory.root / "data/pack";
    REQUIRE(fs::create_directories(pack));
    // An empty CPZ1 index and a PSS0 script containing one yield instruction.
    std::string archive(16, '\0');
    archive.replace(0, 4, "CPZ1");
    std::string start(50, '\0');
    start.replace(0, 4, "PSS0");
    start[4] = 48;
    start[20] = start[40] = 2;
    start[49] = 0x20;
    std::ofstream(pack / "script.cpz", std::ios::binary).write(archive.data(), archive.size());
    const auto write_start = [&](const char *name, const std::string &bytes) {
        std::ofstream(pack / name, std::ios::binary).write(bytes.data(), bytes.size());
    };
    const auto &files = detection::DiskFiles();
    const auto root = directory.root.u8string();
    const auto classify = [&] { return detection::Inspect(files, root); };

    write_start("start.pss", "PS2A");
    CHECK(classify().engine == "kirikiri");
    REQUIRE(fs::remove(pack / "start.pss"));
    write_start("start.ps3", start);
    CHECK(classify().engine == "kirikiri");
    REQUIRE(fs::remove(pack / "start.ps3"));

    write_start("start.pss", start);
    const auto cvns = classify();
    CHECK(cvns.engine == "cmvs");
    CHECK(cvns.signals == std::vector<std::string>{"cmvs-pss0-cpz"});
    CHECK(cvns.launch_file.empty());
    for (const auto enabled : {false, true}) {
        const auto runtimes = enabled ? std::vector<std::string>{"cmvs"} : std::vector<std::string>{};
        const LaunchEnvironment environment{files, {runtimes, runtimes, {}, true}, {}, {}, {}};
        const auto imported = InspectGameImport(environment, root);
        REQUIRE(imported);
        CHECK(imported->metadata.engine == "cmvs");
        CHECK(imported->route.entry == root);
        CHECK(imported->route.engine_option == "cmvs");
        CHECK(imported->route.host == (enabled ? LaunchHost::Native : LaunchHost::None));
        if (!enabled) CHECK(imported->route.reason == LaunchReason::ProviderMissing);
    }

    for (const auto *legacy : {"start.ps2", "start.ps3"}) {
        write_start(legacy, "PS2A");
        CHECK(classify().engine == "cmvs");
        CHECK(classify().signals == std::vector<std::string>{"cmvs-ps2a-cpz"});
        REQUIRE(fs::remove(pack / legacy));
    }
    std::ofstream(pack / "script.cpz") << "wrong archive";
    CHECK(classify().engine == "kirikiri");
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

TEST_CASE("Launch routing rejects an ordinary executable without affecting import") {
    using namespace aether::native_host;
    const TestDirectory directory;
    const auto root = directory.root.u8string();
    const auto executable = directory.root / "Game.exe";
    const auto &files = detection::DiskFiles();
    const LaunchCapabilities capabilities{{}, {"kirikiri"}, {}, true};
    const LaunchEnvironment environment{files, capabilities, [&](const auto &path) {
        return detection::Inspect(files, path);
    }, {}, {}};

    const auto empty_card = InspectGameImport(environment, root);
    REQUIRE(empty_card);
    CHECK(empty_card->metadata.engine == "kirikiri");
    CHECK(empty_card->route.reason == LaunchReason::UnsupportedGame);
    std::ofstream(executable, std::ios::binary) << "MZ ordinary Windows launcher";

    for (const auto source : {LaunchSource::Library, LaunchSource::Direct, LaunchSource::Probe}) {
        const LaunchRequest request{source, source == LaunchSource::Library ? root : executable.u8string(), "Game.exe"};
        const auto route = ResolveLaunch(environment, request);
        CHECK(route.host == LaunchHost::None);
        CHECK(route.reason == LaunchReason::UnsupportedGame);
        CHECK(std::string_view(LaunchReasonName(route.reason)) == "unsupported_game");
    }
    const auto card = InspectGameImport(environment, root);
    REQUIRE(card);
    CHECK(card->metadata.engine == "kirikiri");
    CHECK(card->launch_file == "Game.exe");
    CHECK(card->route.reason == LaunchReason::UnsupportedGame);
    const auto direct_card = InspectGameImport(environment, executable.u8string());
    REQUIRE(direct_card);
    CHECK(direct_card->title == "Game.exe");
    CHECK(direct_card->route.reason == LaunchReason::UnsupportedGame);

    // An XP3 signature at an unaligned offset is not a bound executable.
    std::ofstream(executable, std::ios::binary) << "MZ" << std::string(15, '\0') << "XP3\r\n \n\x1a\x8b\x67\x01";
    CHECK(ResolveLaunch(environment, {LaunchSource::Direct, executable.u8string()}).reason ==
          LaunchReason::UnsupportedGame);
}

TEST_CASE("Recognized archives, loose projects and optional providers preserve auto launch") {
    using namespace aether::native_host;
    const TestDirectory directory;
    const auto root = directory.root.u8string();
    const auto executable = directory.root / "Game.exe";
    std::ofstream(executable, std::ios::binary) << "MZ ordinary Windows launcher";
    const auto &files = detection::DiskFiles();
    LaunchCapabilities capabilities{{}, {}, {}, true};
    LaunchEnvironment environment{files, capabilities, [&](const auto &path) {
        return detection::Inspect(files, path);
    }, {}, {}};
    LaunchRequest request{LaunchSource::Direct, executable.u8string()};

    SECTION("XP3 bound to the selected executable") {
        std::ofstream(executable, std::ios::binary) << "MZ" << std::string(14, '\0') << "XP3\r\n \n\x1a\x8b\x67\x01";
    }
    SECTION("Loose project under data") {
        REQUIRE(fs::create_directory(directory.root / "data"));
        std::ofstream(directory.root / "data" / "STARTUP.TJS") << "// KiriKiri";
        request.path = root;
    }
    SECTION("XP3 with a custom extension") {
        std::ofstream(directory.root / "data.bin", std::ios::binary) << "XP3\r\n \n\x1a\x8b\x67\x01";
        request.path = root;
    }
    SECTION("7z repacked as a data file") {
        std::ofstream(directory.root / "game.DAT", std::ios::binary) << "7z\xbc\xaf\x27\x1c";
        request.path = root;
    }
    SECTION("Hand-selected archive") {
        const auto archive = directory.root / "second.XP3";
        std::ofstream(archive) << "archive identity";
        request.source = LaunchSource::Library;
        request.path = root;
        request.selected_file = "second.XP3";
        CHECK(ResolveLaunch(environment, request).entry == archive.u8string());
    }
    SECTION("Provider eligible for automatic dispatch") {
        static TestProbe probe;
        probe = {"/global/game.exe", 1};
        static const auto provider = TestProvider("auto-only", probe);
        REQUIRE(engine_register_runtime_provider(&provider) == ENGINE_RESULT_OK);
        capabilities.providers = {"auto-only"};
        CHECK(ResolveLaunch(environment, request).reason == LaunchReason::UnsupportedGame);
        environment.globalize = [](const std::string &) { return "/global/game.exe"; };
    }

    const auto route = ResolveLaunch(environment, request);
    CHECK(route.host == LaunchHost::Legacy);
    CHECK(route.engine_option == "auto");
}
