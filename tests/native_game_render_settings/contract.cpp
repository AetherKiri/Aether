#include "aether/native_host/frame_output.h"
#include "aether/native_host/game_render_settings.h"
#include "aether/native_host/runtime_playback.h"
#include "fixture.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <iterator>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace {
namespace fs = std::filesystem;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message ? message : "Portable scaling contract failed.");
}

void Write(const fs::path &path, std::string_view bytes) {
    std::ofstream file(path, std::ios::binary);
    file.write(bytes.data(), bytes.size());
    Check(file.good(), "write the rendering fixture");
}

bool IsMode(const char *actual, std::string_view expected) {
    return actual && actual == expected;
}

struct Scratch {
    const fs::path root = fs::temp_directory_path() / ("aether-render-settings-" +
        std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));

    Scratch() { Check(fs::create_directory(root), "create scratch directory"); }
    ~Scratch() {
        std::error_code error;
        fs::remove_all(root, error);
    }
};

constexpr std::string_view nearest =
    R"({"rendering":{"upscale_algorithm":"nearest","output_resolution":"4k"},"text":{"encoding":"GBK"}})";
constexpr std::string_view smooth = R"({"rendering":{"upscale_algorithm":"smooth"}})";

void CheckConfig(const fs::path &game) {
    fs::create_directory(game);
    const auto path = game.u8string();
    const auto config = game / "aether_config.json";
    const auto entry = game / fs::u8path(u8"启动.exe");
    Write(entry, "fixture");
    Check(aether_game_render_scaling(nullptr) == nullptr && aether_game_render_scaling("") == nullptr &&
              aether_game_render_scaling(path.c_str()) == nullptr, "missing input and config follow app settings");
    Write(config, nearest);
    const auto settings = aether_game_render_read_settings(path.c_str());
    Check(IsMode(settings.scaling, "nearest") && IsMode(settings.output_resolution, "4k") &&
              IsMode(aether_game_render_scaling(entry.u8string().c_str()), "nearest"),
          "read both settings in the selected directory and the filter beside a file entry");
    std::ifstream source(config, std::ios::binary);
    Check(std::string(std::istreambuf_iterator<char>(source), {}) == nearest, "lookup preserves all source bytes");
    source.close();

    Write(config, "\xef\xbb\xbf" + std::string(smooth));
    Check(IsMode(aether_game_render_scaling(path.c_str()), "linear"), "UTF-8 BOM and the smooth alias follow Godot");
    Write(config, R"({"rendering":{"upscale_algorithm":"linear"}})");
    Check(IsMode(aether_game_render_scaling(path.c_str()), "linear"), "canonical linear is supported");
    for (const auto *mode : {"original", "1080p", "2k", "4k"}) {
        Write(config, std::string(R"({"rendering":{"upscale_algorithm":"bicubic","output_resolution":")") +
                          mode + "\"}}");
        const auto resolved = aether_game_render_read_settings(path.c_str());
        Check(IsMode(resolved.scaling, "bicubic") && IsMode(resolved.output_resolution, mode),
              "advanced sampling and resolution are read independently");
    }
    for (const auto *mode : {"", "1080P", "1440p", "2160p", " 4k", "future"}) {
        Write(config, std::string(R"({"rendering":{"upscale_algorithm":"nearest","output_resolution":")") +
                          mode + "\"}}");
        const auto resolved = aether_game_render_read_settings(path.c_str());
        Check(IsMode(resolved.scaling, "nearest") && !resolved.output_resolution,
              "a portable file must use the exact output preset ID");
    }
    Write(config, R"({"rendering":{"upscale_algorithm":"nearest","output_resolution":false}})");
    Check(!aether_game_render_read_settings(path.c_str()).output_resolution,
          "invalid resolution type inherits without rejecting the supported filter");

    Write(config, R"({"rendering":{"upscale_algorithm":"lanczos"}})");
    Check(IsMode(aether_game_render_scaling(path.c_str()), "lanczos"), "canonical Lanczos is portable");
    Write(config, R"({"rendering":{"upscale_algorithm":"metalfx_spatial"}})");
    Check(IsMode(aether_game_render_scaling(path.c_str()), "metalfx_spatial"), "canonical MetalFX Spatial is portable");
    for (const auto *mode : {"", "Nearest", "Bicubic", "Lanczos", "MetalFX", "future"}) {
        Write(config, std::string(R"({"rendering":{"upscale_algorithm":")") + mode + "\"}}");
        Check(!aether_game_render_scaling(path.c_str()), "inherit or leave an unsupported filter to its original host");
    }
    for (const auto *invalid : {"[]", "{", R"({"rendering":false})", R"({"rendering":{"upscale_algorithm":3}})",
                                R"({"text":{"upscale_algorithm":"nearest"}})"}) {
        Write(config, invalid);
        Check(!aether_game_render_scaling(path.c_str()), "malformed or unrelated settings follow the app");
    }
    Write(config, std::string(nearest) + '\0' + "trailing bytes");
    Check(!aether_game_render_scaling(path.c_str()), "an embedded NUL cannot hide trailing bytes");
    Write(config, R"({"other":")" "\xff" R"(","rendering":{"upscale_algorithm":"nearest"}})");
    Check(!aether_game_render_scaling(path.c_str()), "invalid UTF-8 follows the app");

    std::string bounded(nearest);
    bounded.resize(1024 * 1024, ' ');
    Write(config, bounded);
    Check(IsMode(aether_game_render_scaling(path.c_str()), "nearest"), "accept the exact Godot size limit");
    bounded.push_back(' ');
    Write(config, bounded);
    Check(!aether_game_render_scaling(path.c_str()), "reject an over-limit document");
    fs::remove(config);
    fs::create_directory(config);
    Check(!aether_game_render_scaling(path.c_str()), "ignore a non-file configuration");
}

void CheckFrameOutput() {
    Check(aether_game_render_sampling_flags("linear", "nearest", "nearest") == 0 &&
          aether_game_render_sampling_flags("nearest", "linear", "linear") == AETHER_FRAME_OUTPUT_NEAREST &&
          aether_game_render_sampling_flags("lanczos", "nearest", "linear") == AETHER_FRAME_OUTPUT_LANCZOS &&
          aether_game_render_sampling_flags("metalfx_spatial", "bicubic", "linear") ==
              AETHER_FRAME_OUTPUT_METALFX_SPATIAL &&
          aether_game_render_sampling_flags(nullptr, "linear", "nearest") == 0 &&
          aether_game_render_sampling_flags("", nullptr, "nearest") == AETHER_FRAME_OUTPUT_NEAREST &&
          aether_game_render_sampling_flags(nullptr, nullptr, "bicubic") == AETHER_FRAME_OUTPUT_BICUBIC &&
          aether_game_render_sampling_flags(nullptr, nullptr, "future") == 0,
          "resolve supported Flutter override, portable filter, app default, and bilinear fallback");
    Check(IsMode(aether_game_render_resolve_output_resolution("original", "1080p", "4k"), "original") &&
              IsMode(aether_game_render_resolve_output_resolution("2k", "original", "4k"), "2k") &&
              IsMode(aether_game_render_resolve_output_resolution("1440p", "1080p", "4k"), "1080p") &&
              IsMode(aether_game_render_resolve_output_resolution(nullptr, "original", "4k"), "original") &&
              IsMode(aether_game_render_resolve_output_resolution("", nullptr, "4k"), "4k") &&
              IsMode(aether_game_render_resolve_output_resolution(nullptr, " 4k", "2160p"), "original"),
          "resolve exact presets in order with an explicit original override and a nonnull original fallback");
    auto size_is = [](aether_frame_output_size source, const char *mode, uint32_t width, uint32_t height) {
        const auto resolved = aether_frame_output_dimensions(source, mode);
        return resolved.width == width && resolved.height == height;
    };
    Check(size_is({640, 480}, "1080p", 1440, 1080) &&
          size_is({640, 480}, "2k", 1920, 1440) &&
          size_is({640, 480}, "4k", 2880, 2160), "fit and upscale 4:3 frames");
    Check(size_is({2560, 1440}, "1080p", 1920, 1080) &&
          size_is({480, 640}, "1080p", 810, 1080) &&
          size_is({900, 1600}, "1080p", 608, 1080) &&
          size_is({2560, 900}, "2k", 2560, 900), "fit larger, portrait, and width-bound frames with nearest rounding");
    Check(size_is({640, 480}, "original", 640, 480) &&
          size_is({640, 480}, "future", 640, 480) &&
          size_is({640, 480}, nullptr, 640, 480), "original and unconfigured output preserve source dimensions");
    Check(size_is({0, 480}, "1080p", 0, 0) &&
          size_is({std::numeric_limits<uint32_t>::max(), 1}, "4k", 0, 0) &&
          size_is({1, 100000}, "1080p", 1, 1080), "invalid dimensions are rejected and valid dimensions never round to zero");

    std::array<uint8_t, 24> rgba{
        0, 20, 40, 10, 100, 40, 60, 20, 253, 253, 253, 253,
        200, 60, 80, 30, 240, 80, 100, 40, 253, 253, 253, 253,
    };
    const aether_frame_output_source source{rgba.data(), 20, 12, {2, 2}};
    std::array<uint8_t, 48> pixels;
    pixels.fill(254);
    aether_frame_output_target target{pixels.data(), 44, 16, {3, 3}};
    auto pixel_is = [&](size_t offset, std::array<uint8_t, 4> expected) {
        return std::equal(expected.begin(), expected.end(), pixels.begin() + offset);
    };
    Check(aether_frame_output_blit(&source, &target, AETHER_FRAME_OUTPUT_NEAREST) &&
              pixel_is(0, {0, 20, 40, 10}) && pixel_is(4, {100, 40, 60, 20}) &&
              pixel_is(20, {240, 80, 100, 40}), "nearest uses pixel centers and preserves straight alpha");
    Check(aether_frame_output_blit(&source, &target, 0) &&
              pixel_is(4, {50, 30, 50, 15}) && pixel_is(20, {135, 50, 70, 25}),
          "bilinear interpolates all RGBA channels in two dimensions");
    Check(aether_frame_output_blit(&source, &target, AETHER_FRAME_OUTPUT_BGRA | AETHER_FRAME_OUTPUT_OPAQUE) &&
              pixel_is(20, {70, 50, 135, 255}) && pixel_is(40, {100, 80, 240, 255}),
          "the same scaler can write BGRA and opaque alpha");
    Check(pixel_is(12, {254, 254, 254, 254}) && pixel_is(28, {254, 254, 254, 254}) &&
          pixel_is(44, {254, 254, 254, 254}), "respect destination stride and leave all padding untouched");

    target.size = {1, 1};
    Check(aether_frame_output_blit(&source, &target, 0) &&
              pixel_is(0, {135, 50, 70, 25}), "downsampling uses the same coordinate rule");
    target.size = {2, 2};
    Check(aether_frame_output_blit(&source, &target, 0) &&
              pixel_is(16, {200, 60, 80, 30}), "matching sources can copy straight into a padded surface");
    Check(aether_frame_output_blit(&source, &target, AETHER_FRAME_OUTPUT_BGRA) &&
              pixel_is(16, {80, 60, 200, 30}), "matching sources can also swizzle without resampling");
    target.byte_count = 23;
    Check(!aether_frame_output_blit(&source, &target, 0),
          "a surface lacking its last source-sized row cannot be written");
    target.byte_count = pixels.size();
    target.stride_bytes = std::numeric_limits<size_t>::max();
    Check(!aether_frame_output_blit(&source, &target, 0),
          "an oversized stride cannot overflow the last-row check");
    target = {rgba.data(), rgba.size(), 12, {2, 2}};
    Check(!aether_frame_output_blit(&source, &target, 0), "overlapping views are rejected");
}

double ReferenceKernel(double offset, uint32_t sampling) {
    const double distance = std::abs(offset);
    if (sampling == AETHER_FRAME_OUTPUT_BICUBIC) {
        // In terms of distance from the sampled texel, Catmull–Rom is the
        // cubic convolution kernel with parameter -1/2.
        if (distance < 1) return 1 + distance * distance * (1.5 * distance - 2.5);
        if (distance < 2) return 2 + distance * (-4 + distance * (2.5 - 0.5 * distance));
        return 0;
    }
    constexpr double pi = 3.14159265358979323846;
    auto sinc = [](double x) { return std::abs(x) < 0.0001 ? 1.0 : std::sin(pi * x) / (pi * x); };
    return distance < 3 ? sinc(distance) * sinc(distance / 3) : 0;
}

std::array<int, 4> ReferencePixel(const aether_frame_output_source &source, aether_frame_output_size size,
                                 uint32_t x, uint32_t y, uint32_t sampling) {
    const double center_x = (x + 0.5) * source.size.width / size.width - 0.5;
    const double center_y = (y + 0.5) * source.size.height / size.height - 0.5;
    const int base_x = static_cast<int>(std::floor(center_x));
    const int base_y = static_cast<int>(std::floor(center_y));
    const int radius = sampling == AETHER_FRAME_OUTPUT_BICUBIC ? 2 : 3;
    std::array<double, 3> values{};
    double total = 0;
    // Direct 2D reference. The production path performs two 1D passes.
    for (int j = base_y + 1 - radius; j <= base_y + radius; ++j) {
        for (int i = base_x + 1 - radius; i <= base_x + radius; ++i) {
            const auto weight = ReferenceKernel(center_x - i, sampling) * ReferenceKernel(center_y - j, sampling);
            const auto sample_x = std::clamp(i, 0, static_cast<int>(source.size.width - 1));
            const auto sample_y = std::clamp(j, 0, static_cast<int>(source.size.height - 1));
            const auto *pixel = source.pixels + sample_y * source.stride_bytes + sample_x * 4;
            for (size_t c = 0; c < values.size(); ++c) values[c] += pixel[c] * weight;
            total += weight;
        }
    }
    if (sampling == AETHER_FRAME_OUTPUT_BICUBIC) total = 1;
    return {
        static_cast<int>(std::round(std::clamp(values[0] / total, 0.0, 255.0))),
        static_cast<int>(std::round(std::clamp(values[1] / total, 0.0, 255.0))),
        static_cast<int>(std::round(std::clamp(values[2] / total, 0.0, 255.0))), 255,
    };
}

void CheckReferenceFrame(const aether_frame_output_source &source, const aether_frame_output_target &target,
                         uint32_t sampling, bool bgra) {
    for (uint32_t y = 0; y < target.size.height; ++y) {
        for (uint32_t x = 0; x < target.size.width; ++x) {
            auto expected = ReferencePixel(source, target.size, x, y, sampling);
            if (bgra) std::swap(expected[0], expected[2]);
            const auto *output = target.pixels + y * target.stride_bytes + x * 4;
            for (size_t channel = 0; channel < 3; ++channel) {
                Check(std::abs(output[channel] - expected[channel]) <= 1, "advanced filter matches 2D shader math");
            }
            Check(output[3] == 255, "advanced filter makes every output pixel opaque");
        }
    }
}

void CheckAdvancedFrameOutput() {
    auto same = [](aether_frame_output_size size, uint32_t width, uint32_t height) {
        return size.width == width && size.height == height;
    };
    const auto bicubic = static_cast<uint32_t>(AETHER_FRAME_OUTPUT_BICUBIC);
    const auto lanczos = static_cast<uint32_t>(AETHER_FRAME_OUTPUT_LANCZOS);
    const auto metalfx = static_cast<uint32_t>(AETHER_FRAME_OUTPUT_METALFX_SPATIAL);
    const auto basic = aether_frame_output_make_plan({1024, 640}, "1080p", {1200, 1000}, AETHER_FRAME_OUTPUT_NEAREST);
    Check(same(basic.intermediate, 1728, 1080) && same(basic.output, 1728, 1080) &&
              basic.sampling == AETHER_FRAME_OUTPUT_NEAREST, "basic output retains existing preset geometry");
    const auto waiting = aether_frame_output_make_plan({1024, 640}, "1080p", {1200, 0}, lanczos);
    Check(same(waiting.intermediate, 1728, 1080) && same(waiting.output, 1728, 1080) && waiting.sampling == 0,
          "an incomplete viewport uses linear at the resolved preset");
    const auto stretch = aether_frame_output_make_plan({1024, 640}, "1080p", {1200, 1000}, bicubic);
    Check(same(stretch.intermediate, 1728, 1080) && same(stretch.output, 1200, 1000) && stretch.sampling == bicubic,
          "viewport axes retain intentional stretch after the preset resize");
    const auto spatial = aether_frame_output_make_plan({1024, 640}, "1080p", {1200, 1000}, metalfx);
    Check(same(spatial.intermediate, 1728, 1080) && same(spatial.output, 1200, 1000) &&
              spatial.sampling == metalfx, "retain the MetalFX request and its resolved viewport");
    const auto capped = aether_frame_output_make_plan({320, 200}, "original", {8192, 4096}, lanczos);
    Check(same(capped.intermediate, 320, 200) && same(capped.output, 4096, 2048) && capped.sampling == lanczos,
          "a large physical rectangle caps proportionally");
    const auto invalid = aether_frame_output_make_plan({50, 25}, "original", {50, 25}, bicubic | lanczos);
    Check(same(invalid.intermediate, 0, 0) && same(invalid.output, 0, 0), "reject conflicting sampling modes");

    const std::unique_ptr<aether_frame_output_renderer, decltype(&aether_frame_output_renderer_destroy)> renderer(
        aether_frame_output_renderer_create(), aether_frame_output_renderer_destroy);
    Check(renderer != nullptr, "create reusable renderer");

    constexpr size_t source_stride = 7 * 4 + 4;
    std::array<uint8_t, source_stride * 7> rgba{};
    auto *impulse = rgba.data() + 3 * source_stride + 3 * 4;
    impulse[0] = 255;
    impulse[1] = 70;
    impulse[2] = 17;
    const aether_frame_output_source source{rgba.data(), rgba.size(), source_stride, {7, 7}};
    constexpr size_t target_stride = 9 * 4 + 8;
    std::array<uint8_t, target_stride * 9> pixels;
    const aether_frame_output_target target{pixels.data(), pixels.size(), target_stride, {9, 9}};
    auto at = [&](uint32_t x, uint32_t y) { return pixels.data() + y * target_stride + x * 4; };
    std::array<uint8_t, 2> nearest_impulse_tap{};
    size_t index = 0;
    for (const auto filter : {bicubic, lanczos}) {
        pixels.fill(239);
        const auto plan = aether_frame_output_make_plan(source.size, "original", target.size, filter);
        Check(aether_frame_output_render(renderer.get(), &source, &target, plan, AETHER_FRAME_OUTPUT_BGRA),
              "render padded BGRA impulse fixture");
        CheckReferenceFrame(source, target, filter, true);
        Check(at(4, 4)[0] == 17 && at(4, 4)[1] == 70 && at(4, 4)[2] == 255,
              "both final kernels preserve the exact isolated impulse at its integer center");
        nearest_impulse_tap[index++] = at(3, 4)[2];
        for (uint32_t y = 0; y < target.size.height; ++y) {
            Check(std::all_of(at(target.size.width, y), pixels.data() + (y + 1) * target_stride,
                              [](uint8_t value) { return value == 239; }), "advanced filters leave row padding intact");
        }
    }
    Check(nearest_impulse_tap[0] == 49 && nearest_impulse_tap[1] == 60,
          "fractional impulse response distinguishes Catmull–Rom and Lanczos3");
    Check(!aether_frame_output_blit(&source, &target, bicubic | lanczos), "one-pass blit rejects mixed filters");

    // Hard edges, non-square stretch, and changing pixels with identical
    // source dimensions exercise clamped taps, overshoot, and table reuse.
    for (uint32_t y = 0; y < source.size.height; ++y) {
        for (uint32_t x = 0; x < source.size.width; ++x) {
            auto *pixel = rgba.data() + y * source_stride + x * 4;
            pixel[0] = x < 3 ? 210 : 45;
            pixel[1] = y < 3 ? 0 : 255;
            pixel[2] = (x + y) % 2 == 0 ? 255 : 0;
            pixel[3] = static_cast<uint8_t>(x * 20 + y);
        }
    }
    const auto reused = aether_frame_output_make_plan(source.size, "original", target.size, lanczos);
    Check(aether_frame_output_render(renderer.get(), &source, &target, reused, 0), "reused filter uses fresh pixels");
    CheckReferenceFrame(source, target, lanczos, false);
    const aether_frame_output_target downsampled{pixels.data(), pixels.size(), target_stride, {1, 6}};
    Check(aether_frame_output_blit(&source, &downsampled, bicubic), "resize through a singleton axis");
    CheckReferenceFrame(source, downsampled, bicubic, false);

    const auto staged = aether_frame_output_make_plan(source.size, "1080p", target.size, bicubic);
    const size_t linear_stride = staged.intermediate.width * 4;
    std::vector<uint8_t> linear_pixels(linear_stride * staged.intermediate.height);
    const aether_frame_output_target linear{linear_pixels.data(), linear_pixels.size(), linear_stride, staged.intermediate};
    Check(aether_frame_output_blit(&source, &linear, AETHER_FRAME_OUTPUT_OPAQUE), "create reference preset stage");
    Check(!aether_frame_output_render(nullptr, &source, &target, staged, 0),
          "two-stage scaling requires intermediate storage");
    Check(aether_frame_output_render(renderer.get(), &source, &target, staged, 0), "render two-stage preset and viewport");
    CheckReferenceFrame({linear.pixels, linear.byte_count, linear.stride_bytes, linear.size}, target, bicubic, false);
    const auto bicubic_pixels = pixels;
    auto spatial_staged = staged;
    spatial_staged.sampling = metalfx;
    Check(aether_frame_output_render(renderer.get(), &source, &target, spatial_staged, 0) &&
              pixels == bicubic_pixels, "MetalFX CPU fallback matches both Bicubic stages byte for byte");
    bool shows_preset = false;
    for (uint32_t y = 0; y < target.size.height; ++y) {
        for (uint32_t x = 0; x < target.size.width; ++x) {
            const auto direct = ReferencePixel(source, target.size, x, y, bicubic);
            shows_preset |= std::abs(at(x, y)[2] - direct[2]) > 1;
        }
    }
    Check(shows_preset, "preset resize changes the sampled image before final filtering");
    Check(!aether_frame_output_render(renderer.get(), &source, &downsampled, staged, 0) &&
              !aether_frame_output_render(renderer.get(), &source, &target, staged, AETHER_FRAME_OUTPUT_NEAREST),
          "reject incorrectly sized output and sampling passed as a format flag");
    const auto identity = aether_frame_output_make_plan(source.size, "original", source.size, lanczos);
    const aether_frame_output_target identity_pixels{pixels.data(), pixels.size(), target_stride, source.size};
    Check(aether_frame_output_render(nullptr, &source, &identity_pixels, identity, 0) &&
              at(0, 0)[0] == rgba[0] && at(0, 0)[3] == 255, "an identity viewport still applies the advanced alpha rule");
}

void CheckPlayback(const fs::path &scratch, const char *font) {
    bool has_rfvp = false;
    for (size_t index = 0; index < aether_runtime_playback_provider_count(); ++index) {
        if (IsMode(aether_runtime_playback_provider_at(index), "rfvp")) has_rfvp = true;
    }
    if (!has_rfvp) {
        std::cout << "RFVP not present; checked portable rendering lookup only.\n";
        return;
    }
    const auto game = scratch / "library-game";
    const auto nested = game / "disc";
    const auto storage = (scratch / "support").u8string();
    fs::create_directories(nested);
    fs::create_directory(scratch / "support");
    const auto scenario = nested / "game.hcb";
    write_input_fixture(scenario);
    const auto outer_config = game / "aether_config.json";
    constexpr auto nearest_1080p = R"({"rendering":{"upscale_algorithm":"nearest","output_resolution":"1080p"}})";
    Write(outer_config, nearest_1080p);
    Write(nested / "aether_config.json", smooth);

    const std::unique_ptr<aether_runtime_playback, decltype(&aether_runtime_playback_destroy)> player(
        aether_runtime_playback_create(), aether_runtime_playback_destroy);
    Check(player && !aether_runtime_playback_game_scaling(player.get()), "idle player has no portable filter");
    auto open = [&](const fs::path &path, const char *selection) {
        const bool result = aether_runtime_playback_open(
            player.get(), path.u8string().c_str(), selection, storage.c_str(), font);
        Check(result, aether_runtime_playback_error(player.get()));
        aether_runtime_launch_info route{};
        Check(aether_runtime_playback_launch_info(player.get(), &route) &&
                  IsMode(route.runtime, "rfvp") && IsMode(route.host, "native"),
              "the nested HCB uses the actual standalone RFVP launch route");
    };
    open(game, "disc/game.hcb");
    Check(IsMode(aether_runtime_playback_game_scaling(player.get()), "nearest"),
          "a selected nested entry takes the filter from the library game root");
    Check(aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 1080,
          "callers without a setter still inherit the portable preset from the library root");
    Check(aether_runtime_playback_output_sampling(player.get()) == AETHER_FRAME_OUTPUT_NEAREST,
          "the same nested launch snapshots the portable sampling filter for its output blit");
    aether_runtime_playback_set_output_sampling(player.get(), "linear", "nearest");
    Check(aether_runtime_playback_output_sampling(player.get()) == 0,
          "an explicit Flutter filter overrides the portable filter for the output blit");
    aether_runtime_playback_set_output_resolution(player.get(), "2k", "4k");
    const auto override_target = aether_runtime_playback_output_size(player.get(), {1024, 640});
    Check(override_target.width == 2304 && override_target.height == 1440,
          "the explicit preset sets the target");
    aether_runtime_playback_set_output_resolution(player.get(), "original", "4k");
    Check(aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 640,
          "an explicit original avoids resampling even with a portable preset and app default");
    aether_runtime_playback_set_output_resolution(player.get(), "1440p", "4k");
    Check(aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 1080,
          "an unknown override falls back to the portable preset before the app default");
    const auto white_pixel = [](const uint8_t *pixel) {
        return pixel[0] == 255 && pixel[1] == 255 && pixel[2] == 255;
    };
    auto wait_for_pixel = [&](bool drawn) {
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(5);
        do {
            const auto state = aether_runtime_playback_tick(player.get());
            Check(state == AETHER_RUNTIME_PLAYING || state == AETHER_RUNTIME_OPENING,
                  aether_runtime_playback_error(player.get()));
            engine_frame_desc_t frame{};
            if (const auto *pixels = aether_runtime_playback_read_frame(player.get(), nullptr, &frame)) {
                Check(frame.width == 1024 && frame.height == 640 && frame.stride_bytes >= 4096,
                      "presentation does not replace the provider's original frame descriptor");
                const auto target_size = aether_runtime_playback_output_size(player.get(), {frame.width, frame.height});
                Check(target_size.width == 1728 && target_size.height == 1080,
                      "portable 1080p fits the native RFVP aspect in a separate output buffer");
                const auto *at_source = pixels + 200 * frame.stride_bytes + 200 * 4;
                const auto *at_presented_coordinates = pixels + 337 * frame.stride_bytes + 337 * 4;
                const bool black_at_source = at_source[0] == 0 && at_source[1] == 0 && at_source[2] == 0;
                if ((drawn ? black_at_source : white_pixel(at_source)) && white_pixel(at_presented_coordinates)) return;
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(15));
        } while (std::chrono::steady_clock::now() < deadline);
        Check(false, drawn ? "pointer at game coordinates should draw only in the original frame"
                           : "the authored RFVP white frame should be published");
    };
    wait_for_pixel(false);
    engine_input_event_t input{};
    input.struct_size = sizeof(input);
    input.x = input.y = 200;
    input.type = ENGINE_INPUT_EVENT_POINTER_DOWN;
    aether_runtime_playback_input(player.get(), &input);
    wait_for_pixel(true);
    aether_runtime_playback_set_output_sampling(player.get(), "bicubic", "nearest");
    const auto before_layout = aether_runtime_playback_output_plan(player.get(), {1024, 640});
    Check(before_layout.sampling == 0 && before_layout.output.width == 1728 && before_layout.output.height == 1080,
          "requested advanced filter uses the preset linear route before the viewport is known");
    aether_runtime_playback_set_output_viewport(player.get(), {1280, 800});
    const auto viewport = aether_runtime_playback_output_plan(player.get(), {1024, 640});
    Check(viewport.sampling == AETHER_FRAME_OUTPUT_BICUBIC &&
              viewport.intermediate.width == 1728 && viewport.intermediate.height == 1080 &&
              viewport.output.width == 1280 && viewport.output.height == 800,
          "the live provider sends its frame through the preset and then the physical viewport");
    engine_frame_desc_t raw{};
    const auto *raw_pixels = aether_runtime_playback_read_frame(player.get(), nullptr, &raw);
    Check(raw_pixels && raw.width == 1024 && raw.height == 640, "setting a viewport preserves the raw descriptor");
    const aether_frame_output_source frame{
        raw_pixels, raw.stride_bytes * static_cast<size_t>(raw.height), raw.stride_bytes, {raw.width, raw.height}};
    const size_t viewport_stride = viewport.output.width * 4;
    std::vector<uint8_t> rendered(viewport_stride * viewport.output.height);
    const aether_frame_output_target presented{rendered.data(), rendered.size(), viewport_stride, viewport.output};
    const std::unique_ptr<aether_frame_output_renderer, decltype(&aether_frame_output_renderer_destroy)> renderer(
        aether_frame_output_renderer_create(), aether_frame_output_renderer_destroy);
    Check(renderer && aether_frame_output_render(renderer.get(), &frame, &presented, viewport, 0),
          "render the actual RFVP frame through both scaling stages");
    const auto *at_viewport = rendered.data() + 260 * viewport_stride + 260 * 4;
    Check(at_viewport[0] == 0 && at_viewport[1] == 0 && at_viewport[2] == 0 && at_viewport[3] == 255 &&
              white_pixel(rendered.data() + 200 * viewport_stride + 200 * 4),
          "physical-viewport output shows the pointer marker at the scaled original game coordinate");
    aether_runtime_playback_set_output_sampling(player.get(), "linear", "nearest");
    input.type = ENGINE_INPUT_EVENT_POINTER_UP;
    aether_runtime_playback_input(player.get(), &input);
    Write(outer_config, smooth);
    Check(IsMode(aether_runtime_playback_game_scaling(player.get()), "nearest") &&
              aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 1080,
          "an active session keeps its original settings snapshot");
    aether_runtime_playback_close(player.get());
    Check(!aether_runtime_playback_game_scaling(player.get()) &&
              aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 640,
          "closed session clears portable output settings");
    Write(outer_config, nearest_1080p);
    open(scenario, nullptr);
    Check(IsMode(aether_runtime_playback_game_scaling(player.get()), "linear") &&
              aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 640,
          "direct entry uses its own parent folder and defaults to original output");
    aether_runtime_playback_set_output_sampling(player.get(), "lanczos", nullptr);
    const auto after_close = aether_runtime_playback_output_plan(player.get(), {1024, 640});
    Check(after_close.sampling == 0 && after_close.output.width == 1024 && after_close.output.height == 640,
          "replacement session waits for its own viewport before applying an advanced filter");
    aether_runtime_playback_set_output_resolution(player.get(), nullptr, "4k");
    const auto default_target = aether_runtime_playback_output_size(player.get(), {1024, 640});
    Check(default_target.width == 3456 && default_target.height == 2160,
          "a game without a file preset inherits the app preset");
    const auto missing = (scratch / "missing").u8string();
    Check(!aether_runtime_playback_open(player.get(), missing.c_str(), nullptr, storage.c_str(), font) &&
              !aether_runtime_playback_game_scaling(player.get()) &&
              aether_runtime_playback_output_size(player.get(), {1024, 640}).height == 640,
          "failed replacement clears effective and portable settings");
    std::cout << "Nested RFVP launch, original input, and advanced 1080p-to-viewport output passed.\n";
}
} // namespace

int main(int argc, char **argv) {
    if (argc != 2) {
        std::cerr << "Usage: aether-game-render-settings-contract FONT\n";
        return 2;
    }
    try {
        const Scratch scratch;
        CheckConfig(scratch.root / fs::u8path(u8"配置"));
        CheckFrameOutput();
        CheckAdvancedFrameOutput();
        CheckPlayback(scratch.root, argv[1]);
        std::cout << "Portable game rendering contract passed.\n";
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
