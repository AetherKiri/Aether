#include "frame_output_apple_internal.h"

#include <cstring>
#include <chrono>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <type_traits>
#include <vector>

namespace {
using aether::native_host::AppleFramePresenter;
using aether::native_host::FrameOutputMetalFX;

void Check(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

std::vector<uint8_t> Frame(const aether_frame_output_source &source, aether_frame_output_plan plan,
                           aether_frame_output_apple_renderer *renderer, AppleFramePresenter *presenter = nullptr,
                           id<MTLTexture> texture = nil) {
    NSDictionary *attributes = @{
        (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
    CVPixelBufferRef buffer = nullptr;
    Check(CVPixelBufferCreate(nullptr, plan.output.width, plan.output.height, kCVPixelFormatType_32BGRA,
                              (__bridge CFDictionaryRef)attributes, &buffer) == kCVReturnSuccess,
          "could not allocate a Metal-compatible output buffer");
    const std::unique_ptr<std::remove_pointer_t<CVPixelBufferRef>, decltype(&CVPixelBufferRelease)>
        owned(buffer, CVPixelBufferRelease);
    const size_t row = plan.output.width * 4;
    std::vector<uint8_t> pixels(row * plan.output.height);
    const bool rendered = presenter ? presenter->Present(texture, buffer, plan)
                                    : aether_frame_output_apple_render(renderer, &source, buffer, plan, false);
    Check(rendered, "could not present the test frame");
    Check(CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly) == kCVReturnSuccess,
          "could not read the published buffer");
    const auto *base = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddress(buffer));
    const auto stride = CVPixelBufferGetBytesPerRow(buffer);
    for (uint32_t y = 0; y < plan.output.height; ++y) {
        std::memcpy(pixels.data() + y * row, base + y * stride, row);
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return pixels;
}

#if defined(AETHER_TEST_NATIVE_FRAME_EFFECTS)
void CheckEnhancement(const aether_frame_output_source &source, aether_frame_output_apple_renderer *renderer) {
    namespace fs = std::filesystem;
    struct Scratch {
        const fs::path path = fs::temp_directory_path() / ("aether-apple-effects-" +
            std::to_string(std::chrono::steady_clock::now().time_since_epoch().count()));
        Scratch() { Check(fs::create_directory(path), "could not create a game fixture"); }
        ~Scratch() {
            std::error_code ignored;
            fs::remove_all(path, ignored);
        }
    } game;

    const auto render = [&](const char *settings, aether_frame_output_size size, bool supported) {
        std::ofstream config(game.path / "aether_config.json");
        config << R"({"rendering":)" << settings << "}";
        config.close();
        aether_frame_output_apple_configure_enhancement(renderer, game.path.c_str());
        Check(aether_frame_output_apple_has_enhancement(renderer) == supported, "unexpected portable effect selection");
        const aether_frame_output_plan plan{size, size, 0};
        const auto output = Frame(source, plan, renderer);
        Check(aether_frame_output_apple_enhancement_active(renderer) == supported,
              "reported status must match the presented frame");
        return output;
    };

    const auto original = Frame(source, {source.size, source.size, 0}, renderer);
    const auto first = render(
        R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["fsr1_easu","fsr1_rcas","fxaa"]})",
        source.size, true);
    const auto reversed = render(
        R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["fxaa","fsr1_rcas","fsr1_easu"]})",
        source.size, true);
    Check(first != original && first != reversed, "custom passes must run at original size and preserve order");
    const aether_frame_output_size doubled{source.size.width * 2, source.size.height * 2};
#if defined(AETHER_TEST_NEURAL_FRAME_EFFECTS)
    const auto unfiltered = render(R"({"frame_enhancement_kind":"off"})", doubled, false);
    const auto ravu = render(R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["ravu_lite_r2"]})",
                             doubled, true);
    const auto cunny = render(R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["cunny_2x4c"]})",
                              doubled, true);
    const auto nnedi = render(R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["nnedi3_nns16"]})",
                              doubled, true);
    Check(ravu != unfiltered && cunny != unfiltered && nnedi != unfiltered &&
              ravu != cunny && ravu != nnedi && cunny != nnedi,
          "the three portable neural effects must run through the native presenter");
#else
    Check(render(R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["fxaa","ravu_lite_r2"]})",
                 source.size, false) == original,
          "an unsupported node must bypass the whole custom chain");
#endif
    const auto soft = render(R"({"frame_enhancement_kind":"preset","frame_enhancement_mode":"chain_soft"})",
                             doubled, true);
    const auto default_custom = render(R"({"frame_enhancement_kind":"custom"})", doubled, true);
    Check(soft == default_custom, "the soft preset must match the default custom chain");
    const auto reconstructed = render(
        R"({"frame_enhancement_kind":"custom","frame_enhancement_custom_chain":["anime4k_upscale_s"]})", doubled, true);
    const auto fitted = render(
        R"({"frame_enhancement_kind":"preset","frame_enhancement_mode":"chain_basic"})", doubled, true);
    Check(reconstructed != fitted, "explicit Mitchell must run when the 2x graph already matches the target");
    aether_frame_output_apple_configure_enhancement(renderer, nullptr);
    std::cout << "Portable frame enhancement and native presets passed.\n";
}
#endif

void Run() {
    constexpr aether_frame_output_size size{64, 48};
    std::vector<uint8_t> rgba(size.width * size.height * 4);
    for (uint32_t y = 0; y < size.height; ++y) {
        for (uint32_t x = 0; x < size.width; ++x) {
            auto *pixel = rgba.data() + (y * size.width + x) * 4;
            pixel[0] = x < 23 ? 180 : 25;
            pixel[1] = y < 14 ? 76 : 248;
            pixel[2] = (x / 7 + y / 4) % 2 ? 225 : 33;
            pixel[3] = 255;
        }
    }
    const aether_frame_output_source source{rgba.data(), rgba.size(), size.width * 4, size};
    const std::unique_ptr<aether_frame_output_apple_renderer, decltype(&aether_frame_output_apple_renderer_destroy)>
        renderer(aether_frame_output_apple_renderer_create(), aether_frame_output_apple_renderer_destroy);
    Check(renderer != nullptr, "could not allocate the Apple frame renderer");
#if defined(AETHER_TEST_NATIVE_FRAME_EFFECTS)
    CheckEnhancement(source, renderer.get());
#endif
    auto check_fallback = [&](aether_frame_output_plan plan) {
        const auto fallback = Frame(source, plan, renderer.get());
        plan.sampling = AETHER_FRAME_OUTPUT_BICUBIC;
        Check(fallback == Frame(source, plan, renderer.get()), "ineligible Spatial output must use Bicubic");
    };

    const auto device = MTLCreateSystemDefaultDevice();
    if (FrameOutputMetalFX::IsAvailable(device)) {
        AppleFramePresenter presenter;
        Check(presenter.Initialize([device newCommandQueue]), "could not initialize the texture path");
        auto *format = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:size.width height:size.height mipmapped:NO];
        format.storageMode = MTLStorageModeShared;
        format.usage = MTLTextureUsageShaderRead;
        const auto texture = [device newTextureWithDescriptor:format];
        Check(texture != nil, "could not allocate the source texture");
        [texture replaceRegion:MTLRegionMake2D(0, 0, size.width, size.height) mipmapLevel:0
                      withBytes:rgba.data() bytesPerRow:source.stride_bytes];

        for (const aether_frame_output_size viewport : {aether_frame_output_size{128, 96}, {160, 120}}) {
            aether_frame_output_plan plan{{96, 72}, viewport, AETHER_FRAME_OUTPUT_METALFX_SPATIAL};
            const auto uploaded = Frame(source, plan, renderer.get());
            Check(uploaded == Frame(source, plan, renderer.get(), &presenter, texture),
                  "raw RGBA and direct Metal texture must use the same two GPU passes");
            plan.sampling = AETHER_FRAME_OUTPUT_BICUBIC;
            Check(uploaded != Frame(source, plan, renderer.get(), &presenter, texture),
                  "supported hardware must use Spatial rather than the GPU Bicubic fallback");
        }
        std::cout << "MetalFX passed for RGBA and Metal textures at two viewport sizes.\n";
    } else {
        check_fallback({{96, 72}, {128, 96}, AETHER_FRAME_OUTPUT_METALFX_SPATIAL});
        std::cout << "Bicubic fallback passed without MetalFX support.\n";
    }

    check_fallback({size, size, AETHER_FRAME_OUTPUT_METALFX_SPATIAL});
    check_fallback({size, {48, 36}, AETHER_FRAME_OUTPUT_METALFX_SPATIAL});
    check_fallback({{80, 60}, {64, 72}, AETHER_FRAME_OUTPUT_METALFX_SPATIAL});
    std::cout << "Bicubic fallback passed for equal, smaller and mixed viewport dimensions.\n";
}
} // namespace

int main() {
    @autoreleasepool {
        try {
            Run();
        } catch (const std::exception &error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
}
