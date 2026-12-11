#include "aether/native_host/launch_router.h"

#include <catch2/catch_test_macros.hpp>

#include <algorithm>

namespace {
using namespace aether::native_host;
namespace detection = aether::game_detection;

struct FixtureFiles : detection::Files {
    std::vector<std::string> files;
    bool FileExists(const std::string &path) const override {
        return std::find(files.begin(), files.end(), path) != files.end();
    }
    bool DirectoryExists(const std::string &path) const override {
        return path == "user://a game " || path == "user://a game /nested";
    }
    std::vector<detection::DirectoryEntry> List(const std::string &, bool) const override {
        return {};
    }
    std::unique_ptr<detection::File> Open(const std::string &) const override {
        return {};
    }
};

struct RouteFixture {
    FixtureFiles files;
    LaunchCapabilities capabilities{{}, {"onscripter"}, {"tyranoscript", "renpy", "flash"}, true};
    std::string detected = "kirikiri";
    std::vector<std::string> signals;
    LaunchEnvironment environment{
        files, capabilities,
        [&](const std::string &root) {
            detection::Result result;
            result.root = root;
            result.engine = detected;
            result.signals = signals;
            return result;
        },
        [](const std::string &, const std::string &runtime) {
            return runtime == "renpy" ? "game" : "resources/app.asar";
        },
        {},
    };
    LaunchRequest request{LaunchSource::Library, "user://a game "};
    LaunchRoute Resolve() const { return ResolveLaunch(environment, request); }
};
} // namespace

TEST_CASE("A library keeps a previously detected engine when its provider is unavailable") {
    RouteFixture fixture;
    fixture.capabilities.native_sessions = {"kirikiri"};
    fixture.request.host = HostPreference::Native;
    fixture.request.previous_runtime = "bgi";
    fixture.signals = {"kirikiri-xp3-or-default"};

    const auto disabled = fixture.Resolve();
    CHECK(disabled.detected_runtime == "kirikiri");
    CHECK(disabled.runtime == "bgi");
    CHECK(disabled.host == LaunchHost::None);
    CHECK(disabled.reason == LaunchReason::ProviderMissing);
    const auto imported = InspectGameImport(fixture.environment, fixture.request.path, "bgi");
    REQUIRE(imported);
    CHECK(imported->metadata.engine == "bgi");
    CHECK(imported->route.reason == LaunchReason::ProviderMissing);

    const auto freshImport = InspectGameImport(fixture.environment, fixture.request.path);
    REQUIRE(freshImport);
    CHECK(freshImport->metadata.engine == "kirikiri");
    CHECK(freshImport->route.host == LaunchHost::Native);
    fixture.request.source = LaunchSource::Direct;
    CHECK(fixture.Resolve().runtime == "kirikiri");

    fixture.request.source = LaunchSource::Library;
    fixture.signals.clear();
    CHECK(fixture.Resolve().runtime == "kirikiri");
    fixture.signals = {"kirikiri-xp3-or-default"};
    fixture.capabilities.native_sessions.push_back("bgi");
    CHECK(fixture.Resolve().runtime == "kirikiri");
    fixture.detected = "bgi";
    fixture.capabilities.providers.push_back("bgi");
    CHECK(fixture.Resolve().host == LaunchHost::Native);
}

TEST_CASE("Shared launch routing preserves all runtime families and engine auto dispatch") {
    RouteFixture fixture;
    for (const std::string id : {
        "kirikiri", "artemis", "onscripter", "renpy", "tyranoscript", "flash",
        "advhd", "exhibit", "bgi", "escude", "entisgls", "catsystem2", "mages", "n2system",
        "minori", "cmvs", "yuris", "siglus", "avg32", "reallive", "uk2", "nexas", "softpal", "wa2", "xsystem4", "xsystem35",
        "system3", "systemc", "rfvp", "systemnnn", "kaguya", "majiro",
    }) {
        CAPTURE(id);
        fixture.detected = id;
        fixture.request.source = id == "flash" ? LaunchSource::Flash : LaunchSource::Library;
        fixture.request.path = id == "flash" ? "user://movie.SWF" : "user://a game ";
        fixture.capabilities.providers = {id};

        const auto route = fixture.Resolve();
        CHECK(route.detected_runtime == id);
        CHECK(route.runtime == id);
        if (id == "tyranoscript" || id == "renpy" || id == "flash") {
            CHECK(route.player == id);
            CHECK(route.host == LaunchHost::Dedicated);
            CHECK(route.provider == ProviderStatus::NotApplicable);
        } else if (id == "kirikiri" || id == "artemis") {
            CHECK(route.engine_option == "auto");
            CHECK(route.provider == ProviderStatus::Deferred);
        } else {
            CHECK(route.engine_option == id);
            CHECK(route.host == LaunchHost::Legacy);
            CHECK(route.provider == ProviderStatus::Registered);
            fixture.capabilities.providers.clear();
            CHECK(fixture.Resolve().reason == LaunchReason::ProviderMissing);
        }
    }
}

TEST_CASE("Shared launch routing selects an ONS session and explains fallback") {
    RouteFixture fixture;
    fixture.detected = "onscripter";
    fixture.capabilities.providers = {"onscripter"};
    CHECK(fixture.Resolve().host == LaunchHost::Legacy);
    CHECK(fixture.Resolve().reason == LaunchReason::StableChannel);

    fixture.request.prerelease = true;
    CHECK(fixture.Resolve().host == LaunchHost::Native);
    fixture.request.host = HostPreference::Legacy;
    CHECK(fixture.Resolve().reason == LaunchReason::LegacyRequested);

    fixture.request.prerelease = false;
    fixture.request.host = HostPreference::Native;
    CHECK(fixture.Resolve().host == LaunchHost::Native);
    fixture.capabilities.native_sessions.clear();
    CHECK(fixture.Resolve().host == LaunchHost::Legacy);
    CHECK(fixture.Resolve().native_requested);
    CHECK(fixture.Resolve().reason == LaunchReason::NativeUnavailable);
    fixture.capabilities.providers.clear();
    CHECK(fixture.Resolve().host == LaunchHost::None);
    CHECK(fixture.Resolve().reason == LaunchReason::ProviderMissing);

    fixture.detected = "renpy";
    fixture.capabilities.dedicated_players.clear();
    CHECK(fixture.Resolve().reason == LaunchReason::PlayerUnavailable);
    fixture.environment.special_entry = [](const auto &, const auto &) { return std::string{}; };
    CHECK(fixture.Resolve().reason == LaunchReason::InvalidProject);
}

TEST_CASE("Game import retains detection and entry hints without a playable host") {
    RouteFixture fixture;
    fixture.files.files = {"user://a game /Game.HCB", "user://a game /notes.txt"};
    fixture.environment.inspect = [](const auto &root) {
        detection::Result result;
        result.engine = "rfvp";
        result.root = root;
        result.signals = {"fvp-hcb"};
        result.launch_file = "Game.HCB";
        return result;
    };
    const auto info = InspectGameImport(fixture.environment, fixture.request.path);
    REQUIRE(info);
    CHECK(info->title == "a game ");
    CHECK(info->metadata.engine == "rfvp");
    CHECK(info->metadata.signals == std::vector<std::string>{"fvp-hcb"});
    CHECK(info->launch_file == "Game.HCB");
    CHECK(info->route.entry == "user://a game /Game.HCB");
    CHECK(info->route.host == LaunchHost::None);
    CHECK(info->route.reason == LaunchReason::ProviderMissing);
    CHECK_FALSE(InspectGameImport(fixture.environment, "user://a game /notes.txt"));
    CHECK_FALSE(InspectGameImport(fixture.environment, "user://missing"));
}

TEST_CASE("Dedicated TyranoScript capability can require an unpacked project") {
    RouteFixture fixture;
    fixture.detected = "tyranoscript";
    CHECK(fixture.Resolve().host == LaunchHost::Dedicated);

    fixture.capabilities.tyrano_asar = false;
    const auto archive = fixture.Resolve();
    CHECK(archive.runtime == "tyranoscript");
    CHECK(archive.entry == "resources/app.asar");
    CHECK(archive.host == LaunchHost::None);
    CHECK(archive.reason == LaunchReason::PlayerUnavailable);

    fixture.environment.special_entry = [](const auto &, const auto &) { return "resources/app/index.html"; };
    CHECK(fixture.Resolve().host == LaunchHost::Dedicated);
    CHECK(fixture.Resolve().entry == "resources/app/index.html");
}

TEST_CASE("Game import distinguishes directory hints and explicit file entries") {
    RouteFixture fixture;
    fixture.files.files = {"user://a game /Disc.XP3"};
    fixture.environment.inspect = [](const auto &root) {
        detection::Result result;
        result.engine = "onscripter";
        result.root = root;
        result.launch_file = "Disc.XP3";
        return result;
    };
    fixture.capabilities.providers = {"onscripter"};
    const auto info = InspectGameImport(fixture.environment, fixture.request.path);
    REQUIRE(info);
    CHECK(info->metadata.launch_file == "Disc.XP3");
    CHECK(info->launch_file.empty());
    CHECK(info->route.entry == fixture.request.path);
    CHECK(info->route.host == LaunchHost::Native);

    fixture.detected = "kirikiri";
    fixture.environment.inspect = [&](const auto &root) {
        detection::Result result;
        result.engine = fixture.detected;
        result.root = root;
        return result;
    };
    const auto archive = InspectGameImport(fixture.environment, fixture.files.files.front());
    REQUIRE(archive);
    CHECK(archive->title == "Disc");
    CHECK(archive->route.entry == fixture.files.files.front());
    CHECK(archive->route.provider == ProviderStatus::Deferred);
}

TEST_CASE("Shared local writable paths match the Godot provider layout") {
    LaunchRoute route;
    route.root = "/games/ AliceSoft ";
    for (const std::string runtime : {"system3", "xsystem35", "xsystem4", "minori", "mages"}) {
        CAPTURE(runtime);
        route.runtime = runtime;
        const auto suffix = runtime == "minori" || runtime == "mages" ? "/" + runtime : "";
        CHECK(LocalGameWritablePath(route) == "/games/ AliceSoft /savedata" + suffix);
    }
    route.runtime = "onscripter";
    CHECK(LocalGameWritablePath(route).empty());
}

TEST_CASE("Library launch file options follow the Godot runtime and directory rules") {
    RouteFixture fixture;
    CHECK(GameLaunchFileOptions(fixture.environment, fixture.request.path).can_select);
    for (const auto *runtime : {"onscripter", "n2system", "xsystem4", "xsystem35", "system3", "tyranoscript"}) {
        CAPTURE(runtime);
        fixture.detected = runtime;
        CHECK_FALSE(GameLaunchFileOptions(fixture.environment, fixture.request.path).can_select);
    }
    fixture.detected = "rfvp";
    CHECK(GameLaunchFileOptions(fixture.environment, fixture.request.path).can_select);
    CHECK(GameLaunchFileOptions(fixture.environment, fixture.request.path).suggestions.empty());
    CHECK_FALSE(GameLaunchFileOptions(fixture.environment, "user://movie.XP3").can_select);
}

TEST_CASE("Native file selection saves the relative launch path and explains invalid picks") {
    RouteFixture fixture;
    fixture.files.files = {"user://a game /nested/ Disc.XP3", "user://a game /Game.EXE", "user://a game /A.HcB"};
    for (const auto *entry : {"nested/ Disc.XP3", "Game.EXE", "A.HcB"}) {
        const auto result = ValidateGameLaunchFile(
            fixture.files, fixture.request.path + "/", fixture.request.path + "/nested/../" + entry);
        CAPTURE(entry);
        CHECK(result.reason == LaunchReason::None);
        CHECK(result.relative == entry);
    }
    for (const auto *path : {"user://a game old/Game.EXE", "user://a game /../Game.EXE", "/other/Game.XP3"}) {
        CAPTURE(path);
        CHECK(ValidateGameLaunchFile(fixture.files, fixture.request.path, path).reason ==
              LaunchReason::EntryOutsideGame);
    }
    CHECK(ValidateGameLaunchFile(fixture.files, fixture.request.path, "user://a game /notes.txt").reason ==
          LaunchReason::UnsupportedEntry);
    CHECK(ValidateGameLaunchFile(fixture.files, fixture.request.path, "user://a game /gone.XP3").reason ==
          LaunchReason::EntryMissing);
}

TEST_CASE("Shared launch routing preserves hand-picked files and nested runtime selection") {
    RouteFixture fixture;
    fixture.files.files = {"user://a game /nested/ My Game.XP3"};
    fixture.request.selected_file = "nested\\.\\ My Game.XP3";
    const auto route = fixture.Resolve();
    CHECK(route.entry == "user://a game /nested/ My Game.XP3");
    CHECK(route.root == "user://a game /nested");

    fixture.environment.inspect = [](const std::string &root) {
        detection::Result result;
        result.engine = root == "user://a game /nested" ? "system3" : "kirikiri";
        return result;
    };
    fixture.capabilities.providers = {"system3"};
    CHECK(fixture.Resolve().detected_runtime == "kirikiri");
    CHECK(fixture.Resolve().runtime == "system3");
    CHECK(fixture.Resolve().entry == "user://a game /nested");

    fixture.request.selected_file = "nested/absent.XP3";
    CHECK(fixture.Resolve().reason == LaunchReason::EntryMissing);
    CHECK(fixture.Resolve().error_entry == "nested/absent.XP3");
    for (const auto *entry : {"../game.xp3", "nested/../../game.xp3", "/tmp/game.xp3",
                             "C:\\game.exe", "res://movie.hcb"}) {
        CAPTURE(entry);
        fixture.request.selected_file = entry;
        CHECK(fixture.Resolve().reason == LaunchReason::EntryOutsideGame);
    }
    fixture.request.selected_file = "nested/invalid.swf";
    CHECK(fixture.Resolve().reason == LaunchReason::UnsupportedEntry);
}

TEST_CASE("Shared launch routing preserves provider startup script rules") {
    RouteFixture fixture;
    fixture.detected = "entisgls";
    fixture.capabilities.providers = {"entisgls", "yuris"};
    fixture.request.selected_file = "scripts/start.exe";
    CHECK(fixture.Resolve().entry == fixture.request.path);
    CHECK(fixture.Resolve().startup_script == "user://a game /scripts/start.exe");
    fixture.detected = "majiro";
    fixture.capabilities.providers.push_back("majiro");
    CHECK(fixture.Resolve().entry == fixture.request.path);
    CHECK(fixture.Resolve().startup_script == "user://a game /scripts/start.exe");
    fixture.request.startup_script = "/override/start";
    CHECK(fixture.Resolve().startup_script == "/override/start");

    fixture.detected = "yuris";
    fixture.request.startup_script.clear();
    fixture.files.files = {"user://a game /data/script/UserScript/start.txt",
                           "user://a game /data/script/userscript/SCENARIO_START.yst"};
    CHECK(fixture.Resolve().startup_script == fixture.files.files[1]);
    fixture.request.source = LaunchSource::Probe;
    CHECK(fixture.Resolve().startup_script.empty());
}

TEST_CASE("QLIE uses its game directory and an archive-relative startup") {
    RouteFixture fixture;
    fixture.detected = "qlie";
    fixture.capabilities.providers = {"qlie"};
    fixture.request.selected_file = "unused/missing.xp3";
    fixture.request.startup_script = "Script\\intro.s";
    const auto route = fixture.Resolve();
    CHECK(route.host == LaunchHost::Legacy);
    CHECK(route.entry == fixture.request.path);
    CHECK(route.engine_option == "qlie");
    CHECK(route.startup_script == "Script/intro.s");
}

TEST_CASE("Direct and probe routing preserve virtual and Windows paths") {
    RouteFixture fixture;
    fixture.detected = "onscripter";
    fixture.capabilities.providers = {"onscripter"};
    fixture.request.host = HostPreference::Native;
    fixture.request.selected_file = "unused/missing.xp3";
    for (const auto source : {LaunchSource::Direct, LaunchSource::Probe}) {
        fixture.request.source = source;
        for (const std::string root : {"user://games/Example", "res://games/Example", "C:/games/Example"}) {
            CAPTURE(root);
            fixture.files.files = {root + "/Game.EXE"};
            fixture.request.path = root == "C:/games/Example" ? "C:\\games\\Example\\Game.EXE" : fixture.files.files.front();
            fixture.request.startup_script = "script\\start.txt";
            const auto route = fixture.Resolve();
            CHECK(route.root == root);
            CHECK(route.entry == root);
            CHECK(route.startup_script == root + "/script/start.txt");
            CHECK(route.engine_option == "onscripter");
            CHECK(route.host == LaunchHost::Native);
            CHECK(route.requested_host == HostPreference::Native);
        }
    }
    fixture.request.startup_script = "res://scripts/start.txt";
    CHECK(fixture.Resolve().startup_script == "res://scripts/start.txt");
    fixture.request.startup_script = "C:\\scripts\\start.txt";
    CHECK(fixture.Resolve().startup_script == "C:/scripts/start.txt");

    fixture.detected = "kirikiri";
    fixture.capabilities.providers.clear();
    fixture.files.files = {"C:/games/Example/Game.XP3"};
    fixture.request.path = "C:\\games\\Example\\Game.XP3";
    CHECK(fixture.Resolve().entry == "C:/games/Example/Game.XP3");
    CHECK(fixture.Resolve().provider == ProviderStatus::Deferred);
    CHECK(fixture.Resolve().reason == LaunchReason::NativeUnavailable);
}

TEST_CASE("SystemNNN routes to its native provider and preserves Godot fallback") {
    RouteFixture fixture;
    fixture.detected = "systemnnn";
    fixture.capabilities.providers = {"systemnnn"};
    fixture.capabilities.native_sessions = {"systemnnn"};
    fixture.request.selected_file = "OldLauncher.EXE";
    fixture.request.prerelease = true;
    auto route = fixture.Resolve();
    CHECK(route.entry == fixture.request.path);
    CHECK(route.engine_option == "systemnnn");
    CHECK(route.provider == ProviderStatus::Registered);
    CHECK(route.requested_host == HostPreference::Automatic);
    CHECK(route.host == LaunchHost::Native);
    fixture.request.host = HostPreference::Legacy;
    CHECK(fixture.Resolve().host == LaunchHost::Legacy);
    CHECK(fixture.Resolve().reason == LaunchReason::LegacyRequested);
    fixture.capabilities.providers.clear();
    CHECK(fixture.Resolve().reason == LaunchReason::ProviderMissing);
}
