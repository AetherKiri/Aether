#include "aether/game_detection.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/save_locations.h"
#include "impacto_host.h"
#include "mages_metal_gpu.h"

#include <chrono>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>
#include <unistd.h>

namespace {
namespace fs = std::filesystem;
namespace host = aether::native_host;

void Require(bool passed, const std::string& message) {
    if (!passed) throw std::runtime_error(message);
}

class TempDirectory {
public:
    TempDirectory() {
        auto pattern = (fs::temp_directory_path() / "aether-mages-XXXXXX").native();
        const char* root = mkdtemp(pattern.data());
        Require(root != nullptr, "Could not create a temporary directory");
        path = root;
    }
    ~TempDirectory() {
        std::error_code error;
        fs::remove_all(path, error);
    }

    fs::path path;
};

void Write(const fs::path& path, std::string_view body) {
    fs::create_directories(path.parent_path());
    std::ofstream output(path);
    output << body;
    Require(bool(output), "Could not write fixture " + path.string());
}

std::string Read(const fs::path& path) {
    std::ifstream input(path);
    Require(bool(input), "Could not read " + path.string());
    return {std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>()};
}

void CheckImpacto(void* handle, int32_t result) {
    if (result == IMPACTO_HOST_OK) return;
    const char* error = impacto_host_get_last_error(handle);
    throw std::runtime_error("Impacto: " + std::to_string(result) + " " + (error ? error : ""));
}

void Check(engine_handle_t handle, engine_result_t result) {
    if (result == ENGINE_RESULT_OK) return;
    throw std::runtime_error("engine: " + std::to_string(result) + " " + engine_get_last_error(handle));
}

void CheckLauncher(const fs::path& root) {
    auto writable = root / "launcher";
    fs::create_directory(writable);
    impacto_host_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = IMPACTO_HOST_API_VERSION;
    desc.data_dir_utf8 = AETHERKIRI_MAGES_TEST_DATA_DIR;
    desc.writable_dir_utf8 = writable.c_str();
    desc.initial_width = 640;
    desc.initial_height = 360;
    void* handle = nullptr;
    CheckImpacto(nullptr, impacto_host_create(&desc, &handle));
    std::unique_ptr<void, decltype(&impacto_host_destroy)> session(handle, impacto_host_destroy);
    CheckImpacto(handle, impacto_host_set_gpu_callbacks(handle, aetherkiri::mages::MetalGpuCallbacks()));
    CheckImpacto(handle, impacto_host_open_game(handle, root.c_str(), "launcher", nullptr));

    uint64_t texture = 0, serial = 0;
    uint32_t width = 0, height = 0;
    CheckImpacto(handle, impacto_host_get_gpu_frame(handle, &texture, &width, &height, &serial));
    Require(texture && width == 640 && height == 360, "Unexpected Impacto launcher frame");
    const auto first = serial;
    CheckImpacto(handle, impacto_host_tick(handle, 16));
    CheckImpacto(handle, impacto_host_get_gpu_frame(handle, &texture, &width, &height, &serial));
    Require(serial > first, "Impacto launcher did not publish a new frame");
    std::vector<uint8_t> buffer(width * height * 4);
    CheckImpacto(handle, impacto_host_read_frame_rgba(handle, buffer.data(), buffer.size()));
    Require(Read(writable / "basepaths.lua").find((writable / "saves").string()) != std::string::npos,
            "Impacto launcher did not set its save root");
}

engine_frame_desc_t ReadFrame(engine_handle_t engine) {
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    Check(engine, engine_get_frame_desc(engine, &frame));
    Require(frame.width && frame.height && frame.stride_bytes == frame.width * 4 &&
            frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888, "Invalid provider frame");
    std::vector<uint8_t> rgba(size_t(frame.stride_bytes) * frame.height, 0xA5);
    Check(engine, engine_read_frame_rgba(engine, rgba.data(), rgba.size()));
    for (size_t pixel = 0; pixel < rgba.size(); pixel += 4) {
        if (rgba[pixel] || rgba[pixel + 1] || rgba[pixel + 2] || rgba[pixel + 3] != 255) {
            throw std::runtime_error("Unexpected RGBA value from the asset-free game renderer");
        }
    }
    return frame;
}

void CheckProvider(const fs::path& scratch, const fs::path& data) {
    // Exercise Impacto's actual profile, renderer and save path with original
    // Lua and no game assets. The named fingerprint selects a regular profile.
    Write(data / "gamedefinitions.lua", R"(
root.GameDefinitions = {
    mo8 = {
        Name = "Aether Metal fixture",
        PcFlatLayout = true,
        GameProfile = root.BasePaths.RootProfilesDir .. "/fixture.lua",
    }
}
)");
    Write(data / "profiles/fixture.lua", R"(
root.LayerCount = 1
root.GameFeatures = GameFeature.Input
root.WindowName = "Aether Metal fixture"
root.DesignWidth = 640
root.DesignHeight = 360
root.Vfs = { Mounts = {} }
)");
    const auto game = scratch / "mo8";
    const auto user = scratch / "app";
    const auto cache = scratch / "cache";
    Write(game / "system.mpk", "");
    Write(user / "saves/mo8/slot.dat", "legacy save");
    Write(user / "saves/mo8/cache/temp", "excluded cache");
    Write(user / "saves/mo6tw/other.dat", "other game");
    fs::create_directory(cache);
    const auto writable = host::PrepareMagesWritableRoot(game, user);
    Require(writable == game / "savedata/mages", "Unexpected portable MAGES writable root");
    const auto bank = writable / "saves/mo8";
    Require(Read(bank / "slot.dat") == "legacy save" && !fs::exists(bank / "cache") &&
            !fs::exists(writable / "saves/mo6tw"), "Wrong MAGES save migration");

    const auto& providers = host::RegisterProviders();
    Require(host::SupportsRuntime("mages"), "MAGES provider unavailable");
    const host::LaunchCapabilities caps{host::RegisteredLaunchProviders(), providers, {}, true};
    const host::LaunchEnvironment env{aether::game_detection::DiskFiles(), caps, {}, {}, {}};
    const auto launch = host::InspectGameImport(env, game.string());
    Require(launch && launch->route.host == host::LaunchHost::Native &&
            launch->route.runtime == "mages" && launch->route.engine_option == "mages",
            "The MAGES fixture did not select shared native playback");

    for (int run = 0; run < 2; ++run) {
        host::RuntimeSession session;
        engine_create_desc_t desc{};
        desc.struct_size = sizeof(desc);
        desc.api_version = ENGINE_API_VERSION;
        desc.writable_path_utf8 = writable.c_str();
        desc.cache_path_utf8 = cache.c_str();
        Check(nullptr, session.Create(desc));
        const auto engine = session.handle();
        const engine_option_t option{"runtime", launch->route.engine_option.c_str()};
        Check(engine, engine_set_option(engine, &option));
        Check(engine, engine_set_surface_size(engine, 640, 360));
        Check(engine, engine_open_game_async(engine, launch->route.entry.c_str(), nullptr));
        uint32_t startup = ENGINE_STARTUP_STATE_RUNNING;
        for (int i = 0; i < 1000 && startup == ENGINE_STARTUP_STATE_RUNNING; ++i) {
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
            Check(engine, engine_get_startup_state(engine, &startup));
        }
        Require(startup == ENGINE_STARTUP_STATE_SUCCEEDED, engine_get_last_error(engine));

        char renderer[128]{};
        Check(engine, engine_get_renderer_info(engine, renderer, sizeof(renderer)));
        Require(std::string_view(renderer).find("render=metal") != std::string_view::npos, renderer);
        const auto first = ReadFrame(engine).frame_serial;
        Check(engine, engine_pause(engine));
        Require(ReadFrame(engine).frame_serial == first, "Pause changed the active frame");
        Check(engine, engine_resume(engine));
        engine_input_event_t input{};
        input.struct_size = sizeof(input);
        input.type = ENGINE_INPUT_EVENT_KEY_DOWN;
        input.key_code = 13;
        Check(engine, engine_send_input(engine, &input));
        input.type = ENGINE_INPUT_EVENT_KEY_UP;
        Check(engine, engine_send_input(engine, &input));
        Check(engine, engine_tick(engine, 16));
        Require(ReadFrame(engine).frame_serial > first, "MAGES provider did not publish after resuming");
        Require(session.Close() == ENGINE_RESULT_OK, "Could not close the MAGES provider");

        Require(Read(writable / "basepaths.lua").find((writable / "saves").string()) != std::string::npos,
                "MAGES provider did not start with the portable save root");
        Require(Read(bank / "slot.dat") == (run ? "local progress" : "legacy save"),
                "Existing local save progress was not preserved");
        Write(bank / "slot.dat", "local progress");
        Write(user / "saves/mo8/slot.dat", "updated legacy save");
        Require(host::PrepareMagesWritableRoot(game, user) == writable, "Could not reopen the local bank");
    }
    const auto external = scratch / "cannot-overwrite";
    Write(external, "outside the writable bank");
    fs::remove(writable / "basepaths.lua");
    fs::create_symlink(external, writable / "basepaths.lua");
    Require(host::PrepareMagesWritableRoot(game, user).empty(), "MAGES accepted a symlink in its writable bank");
    Require(Read(external) == "outside the writable bank", "MAGES touched a path outside its writable bank");
}
}  // namespace

int main(int argc, char** argv) try {
    TempDirectory scratch;
    const auto data = scratch.path / "data";
    Require(setenv("AETHERKIRI_MAGES_DATA_DIR", data.c_str(), 1) == 0, "Could not set the test data directory");
    if (argc == 2 && std::string_view(argv[1]) == "--missing-data") {
        Require(!host::SupportsRuntime("mages"), "A build without MAGES engine data advertised the provider");
        return 0;
    }
    Require(aetherkiri::mages::MetalGpuCallbacks(), "Metal GPU backend unavailable");
    CheckLauncher(scratch.path);
    CheckProvider(scratch.path, data);
    std::cout << "MAGES Metal launcher, shared native frame publisher, and portable saves passed\n";
    return 0;
} catch (const std::exception& error) {
    std::cerr << error.what() << '\n';
    return 1;
}
