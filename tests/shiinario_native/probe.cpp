#include "aether/game_detection.h"
#include "aether/native_host/runtime_session.h"
#include "engine_runtime_provider.h"

#include <nlohmann/json.hpp>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <stdexcept>
#include <string>
#include <thread>
#include <vector>

namespace fs = std::filesystem;
using aether::native_host::RuntimeSession;

namespace {

void Require(bool condition, std::string message) {
    if (!condition) throw std::runtime_error(std::move(message));
}

void Check(engine_handle_t handle, engine_result_t result) {
    if (result != ENGINE_RESULT_OK) {
        const char *err = handle ? engine_get_last_error(handle) : nullptr;
        throw std::runtime_error("engine result " + std::to_string(result) + ": " + (err ? err : ""));
    }
}

void WriteBytes(const fs::path &path, const std::string &content) {
    std::ofstream out(path, std::ios::binary);
    out.write(content.data(), static_cast<std::streamsize>(content.size()));
    Require(out.good(), "Failed to write fixture file: " + path.u8string());
}

void Open(RuntimeSession &session, const fs::path &root, const fs::path &work,
          const fs::path &font, bool explicit_id, bool test_mode) {
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    const std::string work_utf8 = work.u8string();
    desc.writable_path_utf8 = work_utf8.c_str();
    desc.cache_path_utf8 = work_utf8.c_str();
    Check(nullptr, session.Create(desc));
    auto handle = session.handle();
    engine_option_t option{};
    if (!font.empty()) {
        const std::string font_utf8 = font.u8string();
        option.key_utf8 = "default_font";
        option.value_utf8 = font_utf8.c_str();
        Check(handle, engine_set_option(handle, &option));
    }
    if (test_mode) {
        option.key_utf8 = "shiinario.test";
        option.value_utf8 = "1";
        Check(handle, engine_set_option(handle, &option));
    }
    if (explicit_id) {
        option.key_utf8 = "runtime";
        option.value_utf8 = "shiinario";
        Check(handle, engine_set_option(handle, &option));
    }
    const std::string root_utf8 = root.u8string();
    Check(handle, engine_open_game_async(handle, root_utf8.c_str(), nullptr));
    uint32_t startup = ENGINE_STARTUP_STATE_RUNNING;
    for (int i = 0; i < 6000 && startup == ENGINE_STARTUP_STATE_RUNNING; ++i) {
        std::this_thread::sleep_for(std::chrono::milliseconds(10));
        Check(handle, engine_get_startup_state(handle, &startup));
    }
    Require(startup == ENGINE_STARTUP_STATE_SUCCEEDED,
            std::string("Startup failed: ") + engine_get_last_error(handle));
}

void RunSyntheticChecks() {
    aether::native_host::RegisterProviders();
    Require(aether::native_host::SupportsRuntime("shiinario"),
            "Native Host does not support ShiinaRio");
    Require(aether::native_host::UseNativeSession("shiinario", "Native Session", false) &&
            aether::native_host::UseNativeSession("shiinario", "Godot Native", true) &&
            !aether::native_host::UseNativeSession("shiinario", "Godot Native", false) &&
            !aether::native_host::UseNativeSession("shiinario", "Godot", true) &&
            !aether::native_host::UseNativeSession("absent", "Native Session", true),
            "Native routing mismatch");

    const auto stamp = std::to_string(std::chrono::steady_clock::now().time_since_epoch().count());
    const auto fixture = fs::temp_directory_path() / ("aether-shiinario-" + stamp);
    struct Cleanup {
        fs::path path;
        ~Cleanup() {
            std::error_code ec;
            fs::remove_all(path, ec);
        }
    } cleanup{fixture};

    fs::create_directories(fixture);
    // EXE alone must not match.
    WriteBytes(fixture / "game.exe", "MZ");
    Require(engine_probe_runtime_provider("shiinario", fixture.u8string().c_str()) == 0,
            "An EXE alone must not match ShiinaRio");
    Require(aether::game_detection::DetectGame(fixture.u8string()).engine == "kirikiri",
            "An EXE alone must fall back to KiriKiri");

    // Non-WARC .war + RIO.INI must not match.
    WriteBytes(fixture / "data.war", "NOTWARC!");
    WriteBytes(fixture / "RIO.INI", std::string("; comment\r\n[\x92\xc5\x96\xbc\x97\xa2\x8f\x8f v2.47]\r\n", 26));
    Require(engine_probe_runtime_provider("shiinario", fixture.u8string().c_str()) == 0,
            "Invalid WARC header must not match ShiinaRio");

    // Valid WARC 1.7 + Shift-JIS RIO.INI must match (directory and EXE path).
    WriteBytes(fixture / "data.war", std::string("WARC 1.7\0\0\0\0\0\0\0\0", 16));
    Require(engine_probe_runtime_provider("shiinario", fixture.u8string().c_str()) >= 90,
            "Valid WARC 1.7 + Shift-JIS RIO.INI must probe positive");
    Require(aether::game_detection::DetectGame(fixture.u8string()).engine == "shiinario",
            "Directory detection failed for Shift-JIS RIO.INI");
    Require(aether::game_detection::DetectGame((fixture / "game.exe").u8string()).engine == "shiinario",
            "EXE entry detection failed for Shift-JIS RIO.INI");

    // Renamed INI with English "[Rio Shiina v2.37]" header must also match.
    fs::remove(fixture / "RIO.INI");
    WriteBytes(fixture / "CCH.ini", "[Rio Shiina v2.37]\r\nScn=autoexec.scn\r\n");
    Require(engine_probe_runtime_provider("shiinario", fixture.u8string().c_str()) >= 90,
            "Renamed INI with [Rio Shiina] header must probe positive");
    Require(aether::game_detection::DetectGame(fixture.u8string()).engine == "shiinario",
            "Directory detection failed for renamed [Rio Shiina] INI");

    // UTF-8 BOM + "[椎名里緒" header must also match.
    fs::remove(fixture / "CCH.ini");
    WriteBytes(fixture / "RIO.INI", "\xef\xbb\xbf[\xe6\xa4\x8e\xe5\x90\x8d\xe9\x87\x8c\xe7\xb7\x92 v2.49]\n");
    Require(engine_probe_runtime_provider("shiinario", fixture.u8string().c_str()) >= 90,
            "UTF-8 BOM RIO.INI must probe positive");
    Require(aether::game_detection::DetectGame(fixture.u8string()).engine == "shiinario",
            "Directory detection failed for UTF-8 BOM RIO.INI");

    // Unrelated INI header with valid WARC must not match.
    WriteBytes(fixture / "RIO.INI", "[OtherEngine]\nVersion=1\n");
    Require(engine_probe_runtime_provider("shiinario", fixture.u8string().c_str()) == 0,
            "Unrelated INI header must not match ShiinaRio");

    // Exercise provider create/open failure/error/destroy lifecycle cleanly with embedded data materialization.
    RuntimeSession session;
    const auto work = fixture / "work";
    fs::create_directories(work);
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    const std::string work_utf8 = work.u8string();
    desc.writable_path_utf8 = work_utf8.c_str();
    desc.cache_path_utf8 = work_utf8.c_str();
    Check(nullptr, session.Create(desc));
    auto handle = session.handle();
    engine_option_t rt_opt{};
    rt_opt.key_utf8 = "runtime";
    rt_opt.value_utf8 = "shiinario";
    Check(handle, engine_set_option(handle, &rt_opt));
    // The launcher queues shared settings before the first open selects a provider.
    engine_option_t shell_option{};
    shell_option.key_utf8 = "fps_limit";
    shell_option.value_utf8 = "0";
    Check(handle, engine_set_option(handle, &shell_option));
    const std::string root_utf8 = fixture.u8string();
    const auto open_res = engine_open_game(handle, root_utf8.c_str(), nullptr);
    Require(open_res == ENGINE_RESULT_IO_ERROR,
            "The first open must reach the invalid game fixture despite unrelated shell options");
    const std::string err = engine_get_last_error(handle);
    Require(!err.empty(), "Failed open must report a non-empty error");
    // Embedded Formats.Json and ScnOps should have been materialized under work/shiinario-data/.
    bool found_formats = false;
    bool found_scnops = false;
    for (const auto &entry : fs::recursive_directory_iterator(work)) {
        const auto name = entry.path().filename().u8string();
        if (name == "Formats.Json") found_formats = true;
        if (name == "ops_v247.tsv") found_scnops = true;
    }
    Require(found_formats && found_scnops,
            "Embedded ShiinaRio data tables were not materialized during open");
    Require(engine_set_option(handle, &shell_option) == ENGINE_RESULT_NOT_SUPPORTED,
            "Direct calls must report unsupported shell options");
    engine_option_t test_option{};
    test_option.key_utf8 = "shiinario.test";
    test_option.value_utf8 = "1";
    Check(handle, engine_set_option(handle, &test_option));
    Check(handle, session.Close());
}

} // namespace

int main(int argc, char **argv) try {
    if (argc == 1) {
        RunSyntheticChecks();
        std::cout << "shiinario-native-probe: synthetic checks passed\n";
        return 0;
    }
    Require(argc == 4, "Usage: shiinario-native-probe <game copy> <font> <output directory>");
    aether::native_host::RegisterProviders();
    const auto root = fs::canonical(fs::u8path(argv[1]));
    const auto font = fs::canonical(fs::u8path(argv[2]));
    const auto work = fs::absolute(fs::u8path(argv[3]));
    fs::create_directories(work);

    Require(aether::game_detection::DetectGame(root.u8string()).engine == "shiinario",
            "Wrong runtime detected for supplied game");

    RuntimeSession session;
    Open(session, root, work, font, true, true);
    auto handle = session.handle();
    for (int i = 0; i < 60; ++i) {
        Check(handle, engine_tick(handle, 16));
    }

    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    Check(handle, engine_get_frame_desc(handle, &frame));
    Require(frame.width > 0 && frame.height > 0 &&
            frame.stride_bytes == frame.width * 4 &&
            frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888,
            "Invalid ShiinaRio RGBA frame descriptor");

    std::vector<uint8_t> rgba(static_cast<size_t>(frame.stride_bytes) * frame.height);
    Check(handle, engine_read_frame_rgba(handle, rgba.data(), rgba.size()));
    std::ofstream image(work / "frame.ppm", std::ios::binary);
    image << "P6\n" << frame.width << " " << frame.height << "\n255\n";
    for (size_t i = 0; i < rgba.size(); i += 4) {
        Require(rgba[i + 3] == 255, "Non-opaque RGBA pixel");
        image.write(reinterpret_cast<const char *>(&rgba[i]), 3);
    }

    char info_buf[4096]{};
    uint32_t info_written = 0;
    Check(handle, engine_get_plugin_debug_info(handle, info_buf, sizeof(info_buf), &info_written));
    const auto info = nlohmann::json::parse(info_buf);
    Check(handle, engine_pause(handle));
    Check(handle, engine_resume(handle));
    Check(handle, session.Close());
    std::cout << "shiinario-native-probe: " << root.filename().u8string() << " "
              << frame.width << "x" << frame.height << " " << info.dump() << "\n";
    return 0;
} catch (const std::exception &e) {
    std::cerr << e.what() << "\n";
    return 1;
}
