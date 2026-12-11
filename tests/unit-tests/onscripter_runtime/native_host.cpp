#include <catch2/catch_test_macros.hpp>

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_session.h"

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <optional>
#include <string>
#include <thread>
#include <vector>

namespace {

namespace fs = std::filesystem;
using namespace std::chrono_literals;
using aether::native_host::RuntimeSession;

struct TestDirectory {
    const fs::path path = fs::temp_directory_path() /
        ("aether-native-ons-" + std::to_string(
            std::chrono::steady_clock::now().time_since_epoch().count()));

    TestDirectory() { REQUIRE(fs::create_directory(path)); }

    ~TestDirectory() {
        std::error_code error;
        fs::remove_all(path, error);
    }
};

struct OnsEncodingEnvironment {
    static constexpr const char *key = "AETHERKIRI_ONS_ENCODING";
    std::optional<std::string> original;

    OnsEncodingEnvironment() {
        if (const char *value = std::getenv(key)) original = value;
    }

    ~OnsEncodingEnvironment() { Set(original ? original->c_str() : nullptr); }

    static bool Set(const char *value) {
#ifdef _WIN32
        return _putenv_s(key, value ? value : "") == 0;
#else
        return (value ? setenv(key, value, 1) : unsetenv(key)) == 0;
#endif
    }
};

template <typename Predicate>
bool WaitFor(Predicate ready) {
    const auto deadline = std::chrono::steady_clock::now() + 5s;
    do {
        if (ready()) {
            return true;
        }
        std::this_thread::sleep_for(5ms);
    } while (std::chrono::steady_clock::now() < deadline);
    return false;
}

void RequireStarted(engine_handle_t engine) {
    uint32_t state = ENGINE_STARTUP_STATE_IDLE;
    REQUIRE(WaitFor([&] {
        REQUIRE(engine_get_startup_state(engine, &state) == ENGINE_RESULT_OK);
        return state == ENGINE_STARTUP_STATE_SUCCEEDED ||
               state == ENGINE_STARTUP_STATE_FAILED;
    }));
    INFO(engine_get_last_error(engine));
    REQUIRE(state == ENGINE_STARTUP_STATE_SUCCEEDED);
}

bool FrameHasShade(engine_handle_t engine, uint8_t shade, uint64_t &serial) {
    REQUIRE(engine_tick(engine, 5) == ENGINE_RESULT_OK);
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    if (engine_get_frame_desc(engine, &frame) != ENGINE_RESULT_OK) {
        return false;
    }
    REQUIRE(frame.width == 640);
    REQUIRE(frame.height == 480);
    REQUIRE(frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
    REQUIRE(frame.stride_bytes >= frame.width * 4);
    std::vector<uint8_t> pixels(static_cast<size_t>(frame.stride_bytes) * frame.height);
    REQUIRE(engine_read_frame_rgba(engine, pixels.data(), pixels.size()) == ENGINE_RESULT_OK);
    const auto center = (frame.height / 2) * frame.stride_bytes + (frame.width / 2) * 4;
    serial = frame.frame_serial;
    return pixels[center] == shade && pixels[center + 1] == shade && pixels[center + 2] == shade;
}

#if defined(AETHER_TEST_SYSTEM3) || defined(AETHER_TEST_XSYSTEM35) || \
    defined(AETHER_TEST_WA2) || defined(AETHER_TEST_MINORI) || defined(AETHER_TEST_N2SYSTEM)
void StartProvider(RuntimeSession &session, const engine_create_desc_t &description,
                   const std::string &path, const char *runtime, uint32_t expected) {
    REQUIRE(session.Create(description) == ENGINE_RESULT_OK);
    RuntimeSession competing;
    REQUIRE(competing.Create(description) == ENGINE_RESULT_INVALID_STATE);
    const auto engine = session.handle();
    engine_option_t option{};
    option.key_utf8 = "runtime";
    option.value_utf8 = runtime;
    REQUIRE(engine_set_option(engine, &option) == ENGINE_RESULT_OK);
    option.key_utf8 = "default_font";
    option.value_utf8 = AETHER_TEST_RUNTIME_FONT;
    REQUIRE(engine_set_option(engine, &option) == ENGINE_RESULT_OK);
    REQUIRE(engine_open_game_async(engine, path.c_str(), nullptr) == ENGINE_RESULT_OK);
    uint32_t state = ENGINE_STARTUP_STATE_IDLE;
    REQUIRE(WaitFor([&] {
        REQUIRE(engine_get_startup_state(engine, &state) == ENGINE_RESULT_OK);
        return state == ENGINE_STARTUP_STATE_SUCCEEDED || state == ENGINE_STARTUP_STATE_FAILED;
    }));
    INFO(engine_get_last_error(engine));
    REQUIRE(state == expected);
}
#endif

#if defined(AETHER_TEST_SYSTEM3)
void ExerciseSystem3(RuntimeSession &session, const engine_create_desc_t &description,
                     const fs::path &root) {
    const auto game = root / "system3-game";
    REQUIRE(fs::create_directory(game));
    const auto path = game.u8string();
    std::ofstream(game / "ACG.DAT") << "graphics marker";
    std::ofstream(game / "system3.ini") << "[config]\ngame=system3_generic\nencoding=utf8\n";
    std::ofstream(game / "ADISK.DAT") << "invalid archive";
    StartProvider(session, description, path, "system3", ENGINE_STARTUP_STATE_FAILED);
    REQUIRE(session.Close() == ENGINE_RESULT_OK);

    std::vector<uint8_t> archive(768);
    archive[0] = 2;
    archive[2] = 3;
    archive[4] = 4;
    archive[256] = 1;
    archive[257] = 1;
    const std::string page = std::string("\x02\x00", 2) + "'中文测试'A@\x02";
    std::copy(page.begin(), page.end(), archive.begin() + 512);
    std::ofstream stream(game / "ADISK.DAT", std::ios::binary);
    stream.write(reinterpret_cast<const char *>(archive.data()), archive.size());
    stream.close();
    REQUIRE(stream.good());
    StartProvider(session, description, path, "system3", ENGINE_STARTUP_STATE_SUCCEEDED);

    const auto engine = session.handle();
    REQUIRE(engine_pause(engine) == ENGINE_RESULT_OK);
    REQUIRE(engine_resume(engine) == ENGINE_RESULT_OK);
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    REQUIRE(WaitFor([&] {
        REQUIRE(engine_tick(engine, 5) == ENGINE_RESULT_OK);
        return engine_get_frame_desc(engine, &frame) == ENGINE_RESULT_OK && frame.frame_serial > 0;
    }));
    REQUIRE(frame.width == 640);
    REQUIRE(frame.height == 400);
    REQUIRE(frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
    std::vector<uint8_t> pixels(static_cast<size_t>(frame.stride_bytes) * frame.height);
    REQUIRE(engine_read_frame_rgba(engine, pixels.data(), pixels.size()) == ENGINE_RESULT_OK);
    engine_input_event_t input{};
    input.struct_size = sizeof(input);
    input.x = 320;
    input.y = 200;
    input.type = ENGINE_INPUT_EVENT_POINTER_DOWN;
    REQUIRE(engine_send_input(engine, &input) == ENGINE_RESULT_OK);
    input.type = ENGINE_INPUT_EVENT_POINTER_UP;
    REQUIRE(engine_send_input(engine, &input) == ENGINE_RESULT_OK);
    REQUIRE(session.Close() == ENGINE_RESULT_OK);
}
#endif

#if defined(AETHER_TEST_XSYSTEM35)
void ExerciseXSystem35(RuntimeSession &session, const engine_create_desc_t &description,
                       const fs::path &root) {
    const auto game = root / "xsystem35-game";
    REQUIRE(fs::create_directory(game));
    std::vector<uint8_t> archive(1024);
    archive[0] = 1;
    archive[3] = 2;
    archive[6] = 2;
    archive[256] = 1;
    archive[257] = 2;
    archive[512] = 16;
    const uint8_t page[] = {
        'S', '3', '5', '0', 16, 0, 0, 0, 38, 0, 0, 0, 0, 0, 0, 0,
        'W', 'W', 0x02, 0x80, 0x7f, 0x01, 0xe0, 0x7f, 0x58, 0x7f,
        'Y', 0x43, 0x7f, 0x41, 0x7f, '@', 26, 0, 0, 0,
    };
    archive[516] = sizeof(page);
    std::copy(std::begin(page), std::end(page), archive.begin() + 528);
    std::ofstream stream(game / "ADISK.ALD", std::ios::binary);
    stream.write(reinterpret_cast<const char *>(archive.data()), archive.size());
    stream.close();
    REQUIRE(stream.good());

    StartProvider(session, description, game.u8string(), "xsystem35", ENGINE_STARTUP_STATE_SUCCEEDED);
    const auto engine = session.handle();
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    REQUIRE(WaitFor([&] {
        REQUIRE(engine_tick(engine, 5) == ENGINE_RESULT_OK);
        return engine_get_frame_desc(engine, &frame) == ENGINE_RESULT_OK && frame.frame_serial > 0;
    }));
    REQUIRE(frame.width == 640);
    REQUIRE(frame.height == 480);
    REQUIRE(frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
    REQUIRE(engine_pause(engine) == ENGINE_RESULT_OK);
    REQUIRE(engine_resume(engine) == ENGINE_RESULT_OK);
    engine_input_event_t input{};
    input.struct_size = sizeof(input);
    input.key_code = 13;
    input.type = ENGINE_INPUT_EVENT_KEY_DOWN;
    REQUIRE(engine_send_input(engine, &input) == ENGINE_RESULT_OK);
    input.type = ENGINE_INPUT_EVENT_KEY_UP;
    REQUIRE(engine_send_input(engine, &input) == ENGINE_RESULT_OK);
    REQUIRE(session.Close() == ENGINE_RESULT_OK);
}
#endif

#if defined(AETHER_TEST_N2SYSTEM)
void ExerciseN2System(RuntimeSession &session, const engine_create_desc_t &description) {
    StartProvider(session, description, AETHER_TEST_N2SYSTEM_GAME, "n2system", ENGINE_STARTUP_STATE_SUCCEEDED);
    const auto engine = session.handle();
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    REQUIRE(WaitFor([&] {
        REQUIRE(engine_tick(engine, 5) == ENGINE_RESULT_OK);
        return engine_get_frame_desc(engine, &frame) == ENGINE_RESULT_OK && frame.frame_serial > 0;
    }));
    REQUIRE(frame.width == 320);
    REQUIRE(frame.height == 180);
    REQUIRE(frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
    std::vector<uint8_t> pixels(static_cast<size_t>(frame.stride_bytes) * frame.height);
    REQUIRE(engine_read_frame_rgba(engine, pixels.data(), pixels.size()) == ENGINE_RESULT_OK);
    REQUIRE(engine_pause(engine) == ENGINE_RESULT_OK);
    REQUIRE(engine_resume(engine) == ENGINE_RESULT_OK);
    REQUIRE(session.Close() == ENGINE_RESULT_OK);
}
#endif

} // namespace

TEST_CASE("Native host plays and reopens an ONScripter game through the engine ABI") {
    TestDirectory directory;
    auto game = directory.path / "game";
    SECTION("Ordinary game directory") {}
#if !defined(_WIN32)
    SECTION("Game and save paths exceed the original 256-byte buffer") {
        while (game.u8string().size() <= 256) {
            game /= fs::u8path("nested game library 保存 directory");
        }
    }
#endif
    REQUIRE(fs::create_directories(game));
    const auto save = game / "savedata" / "save1.dat";
    const std::string game_path = game.u8string();
    const std::string writable_path = directory.path.u8string();

    std::ofstream script(game / "0.txt");
    script << "*define\ncaption \"Aether native host test\"\ndeletemenu\ngame\n"
              "*start\nsavefileexist %0,1\nif %0=1 loadgame 1\n"
              "bg \"white\",1\nclick\nsavegame 1\n\n"
              "bg \"black\",1\nclick\nend\n";
    script.close();
    REQUIRE(script.good());

    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = writable_path.c_str();
    description.cache_path_utf8 = writable_path.c_str();

    const auto &supported = aether::native_host::RegisterProviders();
    const auto registered = aether::native_host::RegisteredLaunchProviders();
    REQUIRE(std::find(supported.begin(), supported.end(), "onscripter") != supported.end());
    REQUIRE(std::find(registered.begin(), registered.end(), "onscripter") != registered.end());
    REQUIRE(&aether::native_host::RegisterProviders() == &supported);
    REQUIRE(aether::native_host::RegisteredLaunchProviders() == registered);
    RuntimeSession session;
    auto invalid_description = description;
    invalid_description.struct_size = 0;
    REQUIRE(session.Create(invalid_description) == ENGINE_RESULT_INVALID_ARGUMENT);
    REQUIRE(session.handle() == nullptr);

    std::string previous_save;
    for (int visit = 0; visit < 2; ++visit) {
        CAPTURE(visit);
        REQUIRE(session.Create(description) == ENGINE_RESULT_OK);
        REQUIRE(aether::native_host::RegisteredLaunchProviders() == registered);
        RuntimeSession second_session;
        REQUIRE(second_session.Create(description) == ENGINE_RESULT_INVALID_STATE);

        const auto engine = session.handle();
        engine_option_t option{};
        option.key_utf8 = "runtime";
        option.value_utf8 = "onscripter";
        REQUIRE(engine_set_option(engine, &option) == ENGINE_RESULT_OK);
        option.key_utf8 = "default_font";
        option.value_utf8 = AETHER_TEST_RUNTIME_FONT;
        REQUIRE(engine_set_option(engine, &option) == ENGINE_RESULT_OK);
        REQUIRE(engine_open_game_async(engine, game_path.c_str(), nullptr) == ENGINE_RESULT_OK);
        RequireStarted(engine);

        REQUIRE(engine_pause(engine) == ENGINE_RESULT_OK);
        REQUIRE(engine_resume(engine) == ENGINE_RESULT_OK);
        uint64_t black_frame = 0;
        if (visit == 0) {
            uint64_t white_frame = 0;
            REQUIRE(WaitFor([&] { return FrameHasShade(engine, 255, white_frame); }));
            REQUIRE_FALSE(fs::exists(save));

            engine_input_event_t key{};
            key.struct_size = sizeof(key);
            key.key_code = 0x0d; // Windows virtual key code for Return in the engine ABI.
            key.type = ENGINE_INPUT_EVENT_KEY_DOWN;
            REQUIRE(engine_send_input(engine, &key) == ENGINE_RESULT_OK);
            key.type = ENGINE_INPUT_EVENT_KEY_UP;
            REQUIRE(engine_send_input(engine, &key) == ENGINE_RESULT_OK);

            REQUIRE(WaitFor([&] { return FrameHasShade(engine, 0, black_frame); }));
            REQUIRE(black_frame > white_frame);
        } else {
            REQUIRE(WaitFor([&] { return FrameHasShade(engine, 0, black_frame); }));
        }
        std::ifstream slot(save, std::ios::binary);
        REQUIRE(slot.is_open());
        const std::string contents{std::istreambuf_iterator<char>(slot), std::istreambuf_iterator<char>()};
        REQUIRE_FALSE(contents.empty());
        if (visit == 0) {
            previous_save = contents;
        } else {
            REQUIRE(contents == previous_save);
        }
        REQUIRE(session.Close() == ENGINE_RESULT_OK);
        REQUIRE(session.handle() == nullptr);
#if defined(AETHER_TEST_SYSTEM3)
        if (visit == 0) {
            REQUIRE(std::find(supported.begin(), supported.end(), "system3") != supported.end());
            ExerciseSystem3(session, description, directory.path);
        }
#endif
#if defined(AETHER_TEST_XSYSTEM35)
        if (visit == 0) {
            REQUIRE(std::find(supported.begin(), supported.end(), "xsystem35") != supported.end());
            ExerciseXSystem35(session, description, directory.path);
        }
#endif
#if defined(AETHER_TEST_WA2) || defined(AETHER_TEST_MINORI) || defined(AETHER_TEST_N2SYSTEM)
        if (visit == 0) {
#if defined(AETHER_TEST_WA2)
            REQUIRE(std::find(supported.begin(), supported.end(), "wa2") != supported.end());
            const auto empty_wa2 = directory.path / "wa2-game";
            REQUIRE(fs::create_directory(empty_wa2));
            // WA2 can open its fallback UI without retail game files.
            StartProvider(session, description, empty_wa2.u8string(), "wa2", ENGINE_STARTUP_STATE_SUCCEEDED);
            REQUIRE(engine_tick(session.handle(), 16) == ENGINE_RESULT_OK);
            REQUIRE(engine_pause(session.handle()) == ENGINE_RESULT_OK);
            REQUIRE(engine_resume(session.handle()) == ENGINE_RESULT_OK);
            REQUIRE(session.Close() == ENGINE_RESULT_OK);
#endif
#if defined(AETHER_TEST_MINORI)
            REQUIRE(std::find(supported.begin(), supported.end(), "minori") != supported.end());
            StartProvider(session, description, writable_path, "minori", ENGINE_STARTUP_STATE_FAILED);
            REQUIRE(session.Close() == ENGINE_RESULT_OK);
#endif
#if defined(AETHER_TEST_N2SYSTEM)
            REQUIRE(std::find(supported.begin(), supported.end(), "n2system") != supported.end());
            ExerciseN2System(session, description);
#endif
        }
#endif
    }
}

TEST_CASE("Native ONScripter uses the environment encoding behind game-local settings") {
    TestDirectory directory;
    const OnsEncodingEnvironment restore_environment;
    const auto game = directory.path / "game";
    REQUIRE(fs::create_directory(game));
    const auto game_path = game.u8string();
    const auto writable_path = directory.path.u8string();

    // These bytes produce different glyphs in UTF-8, GBK and CP932.
    std::ofstream script(game / "0.txt", std::ios::binary);
    script << "*define\ngame\n*start\nbg \"black\",1\n"
              "lsp 0,\":s/42,42,0,0;#ffffff\xe4\xbd\x9c\xe5\x93\x81\",10,10\n"
              "print 1\n*hold\nwait 100\ngoto *hold\n";
    script.close();
    REQUIRE(script.good());

    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = writable_path.c_str();
    description.cache_path_utf8 = writable_path.c_str();
    aether::native_host::RegisterProviders();

    const auto render = [&](const char *environment, const char *encoding = nullptr) {
        CAPTURE(environment, encoding);
        REQUIRE(OnsEncodingEnvironment::Set(environment));
        RuntimeSession session;
        REQUIRE(session.Create(description) == ENGINE_RESULT_OK);
        const auto engine = session.handle();
        const engine_option_t runtime{"runtime", "onscripter"};
        const engine_option_t font{"default_font", AETHER_TEST_RUNTIME_FONT};
        REQUIRE(engine_set_option(engine, &runtime) == ENGINE_RESULT_OK);
        REQUIRE(engine_set_option(engine, &font) == ENGINE_RESULT_OK);
        if (encoding) {
            const engine_option_t option{"onscripter_encoding", encoding};
            REQUIRE(engine_set_option(engine, &option) == ENGINE_RESULT_OK);
        }
        REQUIRE(aether::native_host::ConfigureStandaloneRuntime(engine, "onscripter", game_path.c_str()) == ENGINE_RESULT_OK);
        REQUIRE(engine_open_game_async(engine, game_path.c_str(), nullptr) == ENGINE_RESULT_OK);
        RequireStarted(engine);

        // The white text sprite is the only nonblack content in this region.
        constexpr size_t region_size = 128;
        std::vector<uint8_t> glyph(region_size * region_size);
        const auto has_glyph = [&] {
            REQUIRE(engine_tick(engine, 5) == ENGINE_RESULT_OK);
            engine_frame_desc_t frame{};
            frame.struct_size = sizeof(frame);
            if (engine_get_frame_desc(engine, &frame) != ENGINE_RESULT_OK || !frame.frame_serial) return false;
            REQUIRE(frame.width == 640);
            REQUIRE(frame.height == 480);
            REQUIRE(frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
            REQUIRE(frame.stride_bytes >= frame.width * 4);
            std::vector<uint8_t> pixels(static_cast<size_t>(frame.stride_bytes) * frame.height);
            REQUIRE(engine_read_frame_rgba(engine, pixels.data(), pixels.size()) == ENGINE_RESULT_OK);
            for (size_t y = 0; y < region_size; ++y) {
                for (size_t x = 0; x < region_size; ++x) {
                    glyph[y * region_size + x] = pixels[y * frame.stride_bytes + x * 4];
                }
            }
            return std::any_of(glyph.begin(), glyph.end(), [](uint8_t pixel) { return pixel != 0; });
        };
        REQUIRE(WaitFor(has_glyph));
        REQUIRE(session.Close() == ENGINE_RESULT_OK);
        return glyph;
    };

    const auto gbk = render(nullptr, "GBK");
    const auto utf8 = render(nullptr, "UTF-8");
    const auto cp932 = render(nullptr, "CP932");
    REQUIRE((gbk != utf8 && gbk != cp932 && utf8 != cp932));
    CHECK((render(" \t uTf-8 \r\n") == utf8));
    CHECK((render(" \t ShIfT-JiS \r\n") == cp932));
    CHECK((render(" \t\r\n", "UTF-8") == utf8));
    CHECK((render(nullptr) == gbk));

    REQUIRE((std::ofstream(game / "ons_args") << "--enc:sjis\n").good());
    CHECK((render("UTF-8") == cp932));
    REQUIRE((std::ofstream(game / "aether_config.json") << R"({"text":{"encoding":"GBK"}})").good());
    CHECK((render("UTF-8") == gbk));
}

TEST_CASE("ONScripter receives the individual hardware Ctrl and Shift keys") {
    TestDirectory directory;
    const auto writable_path = directory.path.u8string();
    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = writable_path.c_str();
    description.cache_path_utf8 = writable_path.c_str();
    aether::native_host::RegisterProviders();

    for (const int code : {0x10, 0xa0, 0xa1, 0x11, 0xa2, 0xa3}) {
        CAPTURE(code);
        const auto game = directory.path / std::to_string(code);
        REQUIRE(fs::create_directory(game));
        const auto game_path = game.u8string();
        const bool shift = code == 0x10 || code == 0xa0 || code == 0xa1;
        std::ofstream script(game / "0.txt");
        script << "*define\ngame\n*start\nbg \"white\",1\n"
               << (shift ? "bexec $0\nif $0!=\"SHIFT\" goto *hold\n" : "click\n")
               << "bg \"black\",1\n*hold\nwait 100\ngoto *hold\n";
        script.close();
        REQUIRE(script.good());

        RuntimeSession session;
        REQUIRE(session.Create(description) == ENGINE_RESULT_OK);
        const auto engine = session.handle();
        const engine_option_t runtime{"runtime", "onscripter"};
        const engine_option_t font{"default_font", AETHER_TEST_RUNTIME_FONT};
        REQUIRE(engine_set_option(engine, &runtime) == ENGINE_RESULT_OK);
        REQUIRE(engine_set_option(engine, &font) == ENGINE_RESULT_OK);
        REQUIRE(engine_open_game_async(engine, game_path.c_str(), nullptr) == ENGINE_RESULT_OK);
        RequireStarted(engine);
        uint64_t initial = 0;
        REQUIRE(WaitFor([&] { return FrameHasShade(engine, 255, initial); }));

        engine_input_event_t key{};
        key.struct_size = sizeof(key);
        key.key_code = code;
        key.modifiers = shift ? 1 : 4;
        key.type = ENGINE_INPUT_EVENT_KEY_DOWN;
        REQUIRE(engine_send_input(engine, &key) == ENGINE_RESULT_OK);
        const auto release = [&] {
            key.type = ENGINE_INPUT_EVENT_KEY_UP;
            key.modifiers = 0;
            REQUIRE(engine_send_input(engine, &key) == ENGINE_RESULT_OK);
        };
        // bexec reports Shift on release. A held Ctrl skips click immediately.
        if (shift) release();
        uint64_t advanced = 0;
        REQUIRE(WaitFor([&] { return FrameHasShade(engine, 0, advanced); }));
        REQUIRE(advanced > initial);
        if (!shift) release();
        REQUIRE(session.Close() == ENGINE_RESULT_OK);
    }
}

TEST_CASE("ONScripter opens the script named by a Windows patch redirect") {
    TestDirectory directory;
    const fs::path game = directory.path / "game";
    const fs::path localized = game / "localized";
    REQUIRE(fs::create_directories(localized));

    const auto write_script = [](const fs::path &path, const char *color,
                                 bool encrypted) {
        std::string script = "*define\ngame\n*start\nbg \"";
        script += color;
        script += "\",1\nclick\nend\n";
        if (encrypted) {
            for (char &byte : script) {
                byte = static_cast<char>(static_cast<unsigned char>(byte) ^ 0x84);
            }
        }
        std::ofstream file(path, std::ios::binary);
        file.write(script.data(), script.size());
        file.close();
        REQUIRE(file.good());
    };
    write_script(game / "nscript.dat", "#404040", true);
    write_script(localized / "nscript.dat", "white", true);

    std::string redirect = "localized";
    uint8_t shade = 255;
    SECTION("Uses the directory referenced by the patch") {}
    SECTION("Keeps the root script when the patch names a missing directory") {
        redirect = "missing";
        shade = 0x40;
    }
    SECTION("Keeps an explicitly supplied plaintext script") {
        write_script(game / "0.txt", "#808080", false);
        shade = 0x80;
    }
    {
        constexpr char signature[] = "MZ\0CreateFileA redirect %s -> %s\0";
        std::ofstream file(game / "nscript_patch.dll", std::ios::binary);
        file.write(signature, sizeof(signature) - 1);
        file << redirect << '\\' << '\0';
        file.close();
        REQUIRE(file.good());
    }

    const std::string writable = directory.path.u8string();
    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = writable.c_str();
    description.cache_path_utf8 = writable.c_str();
    RuntimeSession session;
    REQUIRE(session.Create(description) == ENGINE_RESULT_OK);
    const auto engine = session.handle();
    const engine_option_t runtime{"runtime", "onscripter"};
    const engine_option_t font{"default_font", AETHER_TEST_RUNTIME_FONT};
    REQUIRE(engine_set_option(engine, &runtime) == ENGINE_RESULT_OK);
    REQUIRE(engine_set_option(engine, &font) == ENGINE_RESULT_OK);
    REQUIRE(engine_open_game_async(engine, game.u8string().c_str(), nullptr) == ENGINE_RESULT_OK);
    RequireStarted(engine);

    uint64_t serial = 0;
    REQUIRE(WaitFor([&] { return FrameHasShade(engine, shade, serial); }));
    REQUIRE(session.Close() == ENGINE_RESULT_OK);
}
