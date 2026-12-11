#include "aether/native_host/runtime_playback.h"
#include "engine_runtime_provider.h"
#include "gles_model_gpu.h"

#include <array>
#include <atomic>
#include <cassert>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <set>
#include <string_view>
#include <thread>
#include <vector>

namespace {
using aether::native_host::GlesModelGpu;
using namespace std::chrono_literals;

const std::thread::id owner = std::this_thread::get_id();
std::filesystem::path mixed_root;
std::atomic<int> mixed_opens{0};
int mixed_score = 0;
int mixed_creates = 0;
int mixed_destroys = 0;
constexpr char kMixedLabel[] = "Competing mixed-folder provider";

const engine_runtime_provider_v1_t kCompetitor = [] {
    engine_runtime_provider_v1_t provider{};
    provider.struct_size = sizeof(provider);
    provider.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
    provider.runtime_id_utf8 = "mixed-competitor";
    provider.display_name_utf8 = kMixedLabel;
    provider.priority = 101;
    provider.probe = [](void *, const char *path) { return mixed_root == path ? mixed_score : 0; };
    provider.create = [](void *, const engine_runtime_host_v1_t *host, const engine_create_desc_t *, void **runtime) {
        assert(std::this_thread::get_id() == owner);
        assert(host && !host->reserved_ptr[0]);
        *runtime = &mixed_creates;
        ++mixed_creates;
        return ENGINE_RESULT_OK;
    };
    provider.destroy = [](void *runtime) {
        assert(std::this_thread::get_id() == owner && runtime == &mixed_creates);
        ++mixed_destroys;
    };
    provider.open_game = [](void *runtime, const char *path, const char *) {
        assert(std::this_thread::get_id() != owner && runtime == &mixed_creates && mixed_root == path);
        assert(eglGetCurrentContext() == EGL_NO_CONTEXT);
        ++mixed_opens;
        return ENGINE_RESULT_OK;
    };
    provider.tick = [](void *, uint32_t) { return ENGINE_RESULT_OK; };
    provider.get_renderer_info = [](void *, char *output, uint32_t size) {
        assert(size >= sizeof(kMixedLabel));
        std::memcpy(output, kMixedLabel, sizeof(kMixedLabel));
        return ENGINE_RESULT_OK;
    };
    return provider;
}();

engine_handle_t Start(const char *root, const char *writable, const char *font, const char *startup = nullptr,
                      const char *runtime_id = "auto") {
    engine_create_desc_t desc{};
    desc.struct_size = sizeof(desc);
    desc.api_version = ENGINE_API_VERSION;
    desc.writable_path_utf8 = writable;
    desc.cache_path_utf8 = writable;
    engine_handle_t engine{};
    assert(engine_create(&desc, &engine) == ENGINE_RESULT_OK);
    engine_option_t runtime{};
    runtime.key_utf8 = "runtime";
    runtime.value_utf8 = runtime_id;
    assert(engine_set_option(engine, &runtime) == ENGINE_RESULT_OK);
    engine_option_t default_font{};
    default_font.key_utf8 = "default_font";
    default_font.value_utf8 = font;
    assert(engine_set_option(engine, &default_font) == ENGINE_RESULT_OK);
    assert(engine_open_game_async(engine, root, startup) == ENGINE_RESULT_OK);
    return engine;
}

uint32_t WaitForStartup(engine_handle_t engine) {
    for (const auto deadline = std::chrono::steady_clock::now() + 10s;
         std::chrono::steady_clock::now() < deadline;) {
        uint32_t state = ENGINE_STARTUP_STATE_IDLE;
        assert(engine_get_startup_state(engine, &state) == ENGINE_RESULT_OK);
        if (state == ENGINE_STARTUP_STATE_SUCCEEDED || state == ENGINE_STARTUP_STATE_FAILED) return state;
        std::this_thread::sleep_for(2ms);
    }
    return ENGINE_STARTUP_STATE_IDLE;
}

void ExpectShaderFrame(engine_handle_t engine, const std::array<uint8_t, 3> &rgb) {
    assert(engine_tick(engine, 16) == ENGINE_RESULT_OK);
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    assert(engine_get_frame_desc(engine, &frame) == ENGINE_RESULT_OK);
    assert(frame.width == 320 && frame.height == 180 && frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
    std::vector<uint8_t> rgba(frame.stride_bytes * frame.height);
    assert(engine_read_frame_rgba(engine, rgba.data(), rgba.size()) == ENGINE_RESULT_OK);
    const auto *center = rgba.data() + frame.stride_bytes * (frame.height / 2) + 4 * (frame.width / 2);
    std::cout << "Artemis shader frame RGB " << int(center[0]) << ' ' << int(center[1]) << ' ' << int(center[2])
              << std::endl;
    for (size_t i = 0; i < rgb.size(); ++i) assert(std::abs(int(center[i]) - rgb[i]) <= 1);
}

void AdvanceShaderStory(engine_handle_t engine) {
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.x = 160;
    event.y = 90;
    event.type = ENGINE_INPUT_EVENT_POINTER_DOWN;
    assert(engine_send_input(engine, &event) == ENGINE_RESULT_OK);
    event.type = ENGINE_INPUT_EVENT_POINTER_UP;
    assert(engine_send_input(engine, &event) == ENGINE_RESULT_OK);
}

void TestArtemisShader(const char *root, const char *writable, const char *font, const char *runtime) {
    auto engine = Start(root, writable, font, nullptr, runtime);
    assert(WaitForStartup(engine) == ENGINE_STARTUP_STATE_SUCCEEDED);
    char renderer[4096]{};
    assert(engine_get_renderer_info(engine, renderer, sizeof(renderer)) == ENGINE_RESULT_OK);
    assert(std::string_view(renderer).find("Artemis") != std::string_view::npos);
    ExpectShaderFrame(engine, {255, 0, 0});
    AdvanceShaderStory(engine);
    ExpectShaderFrame(engine, {0, 64, 64});
    AdvanceShaderStory(engine);
    ExpectShaderFrame(engine, {0, 128, 191});
    assert(engine_destroy(engine) == ENGINE_RESULT_OK);
    engine = Start(root, writable, font, nullptr, runtime);
    assert(WaitForStartup(engine) == ENGINE_STARTUP_STATE_SUCCEEDED);
    ExpectShaderFrame(engine, {255, 0, 0});
    assert(engine_destroy(engine) == ENGINE_RESULT_OK);
    std::cout << "Artemis authored fragment dispatch passed for " << runtime << '\n';
}

void SaveModelFrame(engine_handle_t engine, const char *path) {
    for (int tick = 0; tick < 4; ++tick) assert(engine_tick(engine, 16) == ENGINE_RESULT_OK);
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    assert(engine_get_frame_desc(engine, &frame) == ENGINE_RESULT_OK);
    assert(frame.width == 640 && frame.height == 480 && frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888);
    std::vector<uint8_t> rgba(frame.stride_bytes * frame.height);
    assert(engine_read_frame_rgba(engine, rgba.data(), rgba.size()) == ENGINE_RESULT_OK);
    std::ofstream image(path, std::ios::binary);
    image << "P6\n" << frame.width << ' ' << frame.height << "\n255\n";
    std::set<std::array<uint8_t, 3>> colors;
    for (uint32_t y = 0; y < frame.height; ++y) {
        for (uint32_t x = 0; x < frame.width; ++x) {
            const auto *pixel = rgba.data() + static_cast<size_t>(y) * frame.stride_bytes + x * 4;
            colors.insert({pixel[0], pixel[1], pixel[2]});
            image.write(reinterpret_cast<const char *>(pixel), 3);
        }
    }
    assert(image && colors.size() > 250);
    std::cout << "Asynchronous Artemis Haru, " << colors.size() << " rendered RGB values\n";
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 6 && argc != 8) return 2;
    mixed_root = argv[2];
    const auto original_context = eglGetCurrentContext();
    auto pilot = GlesModelGpu::Create();
    assert(pilot);
    {
        GlesModelGpu::Scope owner_context(pilot.get());
        assert(owner_context);
        const auto current = eglGetCurrentContext();
        aether_runtime_playback_provider_count();
        const int haru_score = engine_probe_runtime_provider("artemis", argv[1]);
        mixed_score = engine_probe_runtime_provider("artemis", argv[2]);
        assert(haru_score > 0 && mixed_score == haru_score);
        assert(engine_register_runtime_provider(&kCompetitor) == ENGINE_RESULT_OK);

        auto mixed = Start(argv[2], argv[3], argv[4]);
        assert(WaitForStartup(mixed) == ENGINE_STARTUP_STATE_SUCCEEDED);
        char renderer[256]{};
        assert(engine_get_renderer_info(mixed, renderer, sizeof(renderer)) == ENGINE_RESULT_OK);
        assert(std::string_view(renderer) == kMixedLabel);
        assert(engine_destroy(mixed) == ENGINE_RESULT_OK);
        assert(mixed_creates == 1 && mixed_opens == 1 && mixed_destroys == 1);
        assert(eglGetCurrentContext() == current);
        std::cout << "Auto selected the higher-priority provider on the mixed input\n";

        auto failed = Start(argv[1], argv[3], argv[4], "missing-validation-script.iet");
        assert(WaitForStartup(failed) == ENGINE_STARTUP_STATE_FAILED);
        const char *failure = engine_get_last_error(failed);
        assert(failure && *failure);
        std::cout << "Failed async open reported " << failure << '\n';
        assert(engine_destroy(failed) == ENGINE_RESULT_OK && eglGetCurrentContext() == current);

        auto cancelled = Start(argv[1], argv[3], argv[4]);
        assert(engine_destroy(cancelled) == ENGINE_RESULT_OK && eglGetCurrentContext() == current);
        std::cout << "Immediate teardown joined Artemis startup and restored the owner context\n";

        auto artemis = Start(argv[1], argv[3], argv[4]);
        assert(WaitForStartup(artemis) == ENGINE_STARTUP_STATE_SUCCEEDED);
        SaveModelFrame(artemis, argv[5]);
        assert(engine_destroy(artemis) == ENGINE_RESULT_OK && eglGetCurrentContext() == current);
        if (argc == 8) {
            TestArtemisShader(argv[6], argv[3], argv[4], "artemis");
            TestArtemisShader(argv[7], argv[3], argv[4], "auto");
            assert(eglGetCurrentContext() == current);
        }
    }
    pilot.reset();
    assert(eglGetCurrentContext() == original_context);
}
