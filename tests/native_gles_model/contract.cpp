#include "gles_model_gpu.h"

#include <array>
#include <cassert>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <limits>
#include <thread>

using aether::native_host::GlesModelGpu;

namespace {
using Pixel = std::array<uint8_t, 4>;
using Quad = std::array<tTVPPointD, 6>;

Quad MakeQuad(double width, double height) {
    return {{{0, 0}, {width, 0}, {0, height}, {width, 0}, {0, height}, {width, height}}};
}

template <size_t Width, size_t Height>
auto Read(const TVPGodotGpuBridgeCallbacks &gpu, uint64_t texture) {
    std::array<Pixel, Width * Height> pixels{};
    assert(gpu.read_rgba(texture, pixels.data(), sizeof(pixels), Width * sizeof(Pixel)));
    return pixels;
}

void ExpectPixel(Pixel actual, Pixel expected, const char *operation) {
    if (actual == expected) return;
    std::cerr << operation << " returned";
    for (const auto byte : actual) std::cerr << ' ' << static_cast<int>(byte);
    std::cerr << ", expected";
    for (const auto byte : expected) std::cerr << ' ' << static_cast<int>(byte);
    std::cerr << '\n';
    std::abort();
}

Pixel FloatTexel(float value) {
    uint32_t bits;
    static_assert(sizeof(bits) == sizeof(value));
    std::memcpy(&bits, &value, sizeof(bits));
    return {static_cast<uint8_t>(bits), static_cast<uint8_t>(bits >> 8),
            static_cast<uint8_t>(bits >> 16), static_cast<uint8_t>(bits >> 24)};
}

void TestAdvhdDrawing(const TVPGodotGpuBridgeCallbacks &gpu) {
    // Same source, opacity, background and expected bytes as the Metal contract.
    constexpr Pixel ink{200, 80, 10, 128};
    constexpr uint32_t background = 0x96825a28;
    constexpr uint32_t tvp_alpha = TVP_GODOT_GPU_TRIANGLE_TVP_BLEND | TVP_GODOT_GPU_BLEND_ALPHA;
    const auto source = gpu.create_rgba(1, 1, ink.data(), sizeof(ink));
    const auto target = gpu.create_rgba(2, 2, nullptr, 0);
    const auto quad = MakeQuad(2, 2);
    const auto sample = MakeQuad(1, 1);
    const tTVPRect full(0, 0, 2, 2);
    const struct {
        uint32_t mode;
        Pixel result;
        const char *operation;
    } cases[] = {
        {0, {98, 86, 86, 176}, "Source over"},
        {1, {126, 124, 134, 150}, "Additive RGB"},
        {2, {38, 74, 99, 150}, "Multiply"},
        {TVP_GODOT_GPU_TRIANGLE_SCREEN_ADD_ALPHA, {82, 82, 93, 214}, "Screen with additive alpha"},
        {tvp_alpha, {80, 87, 100, 150}, "TVP fixed-point alpha"},
    };
    assert(source && target);
    for (const auto &test : cases) {
        assert(gpu.clear_rgba(target, background, &full));
        assert(gpu.draw_triangles(target, source, 2, &full, quad.data(), sample.data(), 0.5f, test.mode));
        for (const auto pixel : Read<2, 2>(gpu, target)) ExpectPixel(pixel, test.result, test.operation);
    }

    constexpr Pixel green{40, 230, 30, 255};
    constexpr std::array<Pixel, 2> alpha{{{255, 255, 255, 0}, {40, 50, 60, 128}}};
    const auto mask = gpu.create_rgba(2, 1, alpha.data(), sizeof(alpha));
    const auto artwork = gpu.create_rgba(1, 1, green.data(), sizeof(green));
    const tTVPRect strip(0, 0, 2, 1);
    const auto strip_quad = MakeQuad(2, 1);
    auto mask_coordinates = strip_quad;
    for (auto &point : mask_coordinates) point.x = 2 - point.x;
    Quad source_coordinates;
    source_coordinates.fill({0.5, 0.5});
    assert(mask && artwork && gpu.clear_rgba(target, 0xff1e140a, &full));
    assert(gpu.draw_masked_triangles(target, artwork, mask, 2, &strip, strip_quad.data(), source_coordinates.data(),
                                     mask_coordinates.data(), 1, 0, true));
    auto pixels = Read<2, 2>(gpu, target);
    ExpectPixel(pixels[0], {25, 125, 30, 255}, "Positive alpha over authored green");
    ExpectPixel(pixels[1], {10, 20, 30, 255}, "Transparent positive mask");
    assert(!gpu.draw_masked_triangles(target, artwork, 0, 2, &strip, strip_quad.data(), source_coordinates.data(),
                                      mask_coordinates.data(), 1, 0, true));

    const auto copy = gpu.create_rgba(2, 2, nullptr, 0);
    const tTVPRect bottom(0, 1, 2, 2);
    assert(copy && gpu.copy_rect(copy, target, &bottom, &strip));
    assert(!gpu.copy_rect(target, target, &bottom, &strip) && !gpu.copy_rect(copy, target, &full, &strip));
    gpu.release_texture(target);
    pixels = Read<2, 2>(gpu, copy);
    ExpectPixel(pixels[0], {}, "Copy preserves pixels outside its destination");
    ExpectPixel(pixels[2], {25, 125, 30, 255}, "Copy survives release of its source");
    ExpectPixel(pixels[3], {10, 20, 30, 255}, "Copy preserves row orientation");
    for (const auto handle : {copy, artwork, mask, source}) gpu.release_texture(handle);
}

uint64_t TestAdvhdFilters(const TVPGodotGpuBridgeCallbacks &gpu, const TVPGodotGpuBatchCallbacks &batches) {
    constexpr auto convolution = TVP_GODOT_GPU_BLEND_CONVOLVE_RGBA;
    constexpr auto matrix_mode = TVP_GODOT_GPU_BLEND_COLOR_MATRIX_RGBA;
    constexpr std::array<Pixel, 4> input{{{20, 40, 80, 10}, {60, 100, 140, 50},
                                         {120, 140, 180, 90}, {180, 200, 220, 130}}};
    const auto source = gpu.create_rgba(4, 1, input.data(), sizeof(input));
    const auto convolved = gpu.create_rgba(4, 2, nullptr, 0);
    const auto transformed = gpu.create_rgba(4, 2, nullptr, 0);
    const tTVPRect source_rect(1, 0, 3, 1);
    const tTVPRect destination_rect(1, 1, 3, 2);
    const tTVPRect kernel_rect(1, 1, 5, 4);
    const tTVPRect coefficients_rect(0, 0, 5, 4);
    const tTVPRect full(0, 0, 4, 2);
    constexpr float nan = std::numeric_limits<float>::quiet_NaN();
    constexpr float infinity = std::numeric_limits<float>::infinity();
    const float taps[3][4]{{-1, 0.5f, nan, 16385}, {0, 0, 0, 0}, {0.25f, 0.5f, 99, 0.25f}};
    std::array<Pixel, 6 * 5> kernel{};
    for (size_t row = 0; row < 3; ++row) {
        for (size_t column = 0; column < 4; ++column) {
            kernel[(row + 1) * 6 + column + 1] = FloatTexel(taps[row][column]);
        }
    }
    const auto kernel_texture = gpu.create_rgba(6, 5, kernel.data(), 6 * sizeof(Pixel));
    const float coefficients[4][5]{{0, 0, 1, 0, 0}, {0, 1.5f, 0, 0, -0.21f},
                                   {0, 0, 0, -1, 1}, {nan, infinity, 0, 0.5f, 0.25f}};
    std::array<Pixel, 5 * 4> matrix;
    for (size_t row = 0; row < 4; ++row) {
        for (size_t column = 0; column < 5; ++column) {
            matrix[row * 5 + column] = FloatTexel(coefficients[row][column]);
        }
    }
    const auto matrix_texture = gpu.create_rgba(5, 4, matrix.data(), 5 * sizeof(Pixel));
    assert(source && convolved && transformed && kernel_texture && matrix_texture);
    const auto token = batches.begin_batch();
    assert(token && !batches.begin_batch() && !batches.end_batch(token + 1));
    assert(gpu.clear_rgba(convolved, 0x09090909, &full) && gpu.clear_rgba(transformed, 0x08080808, &full));
    assert(gpu.blend_rect2(convolved, source, kernel_texture, &destination_rect, &source_rect, &kernel_rect,
                           convolution, 4, 0));
    assert(gpu.blend_rect2(transformed, convolved, matrix_texture, &destination_rect, &destination_rect,
                           &coefficients_rect, matrix_mode, 0, 0));
    assert(batches.end_batch(token) && !batches.end_batch(token) && gpu.flush());
    const auto filtered = Read<4, 2>(gpu, convolved);
    ExpectPixel(filtered[4], {9, 9, 9, 9}, "Convolution preserves pixels outside its rectangle");
    ExpectPixel(filtered[5], {110, 130, 165, 80}, "Convolution applies signed and fractional offsets");
    ExpectPixel(filtered[6], {150, 175, 200, 110}, "Convolution clamps inputs at the texture edge");
    assert(!gpu.blend_rect2(source, source, kernel_texture, &source_rect, &source_rect, &kernel_rect,
                            convolution, 4, 0));
    assert(!gpu.blend_rect2(convolved, source, kernel_texture, &destination_rect, &source_rect, &kernel_rect,
                            convolution, 65, 0));
    assert(!gpu.blend_rect2(transformed, convolved, matrix_texture, &destination_rect, &destination_rect,
                            &kernel_rect, matrix_mode, 0, 0));
    for (const auto handle : {source, convolved, kernel_texture, matrix_texture}) gpu.release_texture(handle);
    return transformed;
}

void TestAdvhdFragments(const TVPGodotGpuBridgeCallbacks &gpu, const TVPGodotGpuBatchCallbacks &batches) {
    const auto *fragments = GlesModelGpu::FragmentCallbacks();
    assert(fragments && fragments->struct_size == sizeof(*fragments) &&
           fragments->abi_version == TVP_GODOT_GPU_FILTER_CALLBACKS_ABI_VERSION);
    const auto apply = fragments->apply_fragment;
    constexpr std::array<Pixel, 4> input{{{10, 20, 30, 200}, {50, 60, 70, 220},
                                         {90, 100, 110, 180}, {130, 140, 150, 240}}};
    constexpr Pixel base_color{20, 40, 60, 80};
    const auto source = gpu.create_rgba(2, 2, input.data(), 2 * sizeof(Pixel));
    const auto base = gpu.create_rgba(1, 1, base_color.data(), sizeof(Pixel));
    const auto first = gpu.create_rgba(2, 2, nullptr, 0);
    const auto second = gpu.create_rgba(2, 2, nullptr, 0);
    const auto sample = gpu.create_rgba(1, 1, nullptr, 0);
    assert(source && base && first && second && sample);
    const char *shader = R"GLSL(
#version 100
precision mediump float;
uniform mediump sampler2D texture1;
uniform sampler2D texture0;
uniform highp vec4 parameters[8];
varying lowp vec2 resultCoord0;
void main() {
    vec4 color = texture2D(texture0, resultCoord0);
    vec4 base = texture2D(texture1, resultCoord0);
    gl_FragColor = vec4(color.b + base.r * parameters[0].x, color.r, color.g, color.a * parameters[7].w);
}
)GLSL";
    std::array<uint64_t, 2> textures{source, base};
    std::array<float, 32> parameters{};
    parameters.front() = 0.5f;
    parameters.back() = 0.5f;
    const auto token = batches.begin_batch();
    assert(token && apply(first, textures.data(), 2, shader, parameters.data(), parameters.size()));
    textures.front() = first;
    parameters.front() = 1;
    parameters.back() = 1;
    assert(apply(second, textures.data(), 2, shader, parameters.data(), parameters.size()));
    assert(batches.end_batch(token));
    const auto pixels = Read<2, 2>(gpu, second);
    ExpectPixel(pixels[0], {40, 40, 10, 100}, "Named sampling and changed cached uniforms");
    ExpectPixel(pixels[2], {120, 120, 90, 90}, "Normalized fragment coordinate row orientation");

    const char *resize = R"GLSL(
uniform sampler2D texture0;
varying vec2 resultCoord0;
void main() { gl_FragColor = texture2D(texture0, resultCoord0); }
)GLSL";
    assert(apply(sample, &source, 1, resize, nullptr, 0));
    ExpectPixel(Read<1, 1>(gpu, sample)[0], {70, 80, 90, 210}, "Fragment sampling linearly resizes straight RGBA");
    const char *missing = R"GLSL(
uniform sampler2D texture7;
uniform vec4 parameters[8];
void main() { gl_FragColor = texture2D(texture7, vec2(-2.0)) + parameters[7]; }
)GLSL";
    assert(apply(sample, &source, 1, missing, parameters.data(), 1));
    ExpectPixel(Read<1, 1>(gpu, sample)[0], {0, 0, 0, 255}, "Missing textures and trailing uniforms use stable defaults");

    const char *foreign_uniform = R"GLSL(
uniform sampler2D customTexture;
void main() { gl_FragColor = texture2D(customTexture, vec2(0.5)); }
)GLSL";
    parameters[0] = std::numeric_limits<float>::infinity();
    assert(!apply(source, &source, 1, shader, nullptr, 0));
    assert(!apply(sample, &source, 1, foreign_uniform, nullptr, 0));
    assert(!apply(sample, &source, 1, "void main() { invalid; }", nullptr, 0));
    assert(!apply(sample, &source, 1, shader, parameters.data(), parameters.size()));
    assert(!apply(sample, &source, 1, shader, nullptr, 1));
    assert(!apply(sample, &source, 9, shader, nullptr, 0));
    ExpectPixel(Read<1, 1>(gpu, sample)[0], {0, 0, 0, 255}, "Invalid fragments leave the previous texture intact");
    const char *kernel = R"GLSL(
void main() {
    float taps[3] = float[3](1, -1, 5e-1);
    gl_FragColor = vec4(taps[0] / 4.0, taps[1] / 4.0, taps[2] / 4.0, 1.0);
}
)GLSL";
    assert(apply(sample, &source, 1, kernel, nullptr, 0));
    ExpectPixel(Read<1, 1>(gpu, sample)[0], {64, 0, 32, 255}, "Float array constructors accept legacy integer literals");
    for (const auto handle : {source, base, first, second, sample}) gpu.release_texture(handle);
}

void TestArtemisFragments() {
    const auto host = GlesModelGpu::ArtemisFragmentHost();
    assert(host.struct_size == sizeof(host) && host.api_version == ENGINE_RUNTIME_FRAGMENT_SHADER_API_VERSION);
    constexpr std::array<uint8_t, 10> foreground{255, 0, 0, 255, 0, 128, 0, 0, 255, 0};
    constexpr Pixel blue{0, 0, 255, 255};
    constexpr Pixel half_mask{255, 255, 255, 128};
    std::array<Pixel, 2> output{};
    const engine_runtime_shader_texture_v1_t textures[] = {{"noise", {1, 1, 0, blue.data(), blue.size()}}};
    const float strength[] = {0.25f, 0.5f};
    const float transform[] = {0.0f, 1.0f, 0.0f, 0.0f};
    const float taps[] = {0.0f, 2.9f};
    const float enabled = -1.0f;
    const float step = 1.0f;
    const engine_runtime_shader_constant_v1_t constants[] = {
        {"taps", taps, 2}, {"strength", strength, 2}, {"transform", transform, 4},
        {"enabled", &enabled, 1}, {"maskTransitionStep", &step, 1},
    };
    const char *shader = R"GLSL(#version 100
#extension GL_OES_standard_derivatives : enable
precision mediump float;
uniform sampler2D textureFore;
uniform sampler2D noise;
uniform sampler2D textureMask;
uniform float strength[2];
uniform float alpha;
uniform vec3 colorMultiply;
uniform mat2 transform;
uniform int taps[2];
uniform bool enabled[2];
uniform float maskTransitionStep;
varying vec2 resultCoord0;
varying vec2 resultCoord1;
void main() {
    vec4 foreground = texture2D(textureFore, resultCoord0);
    vec4 supplied = texture2D(noise, resultCoord1);
    vec4 mask = texture2D(textureMask, resultCoord0);
    vec2 rotated = transform * vec2(foreground.r, 1.0);
    gl_FragData[0] = vec4(
        mask.r * 0.25 + maskTransitionStep,
        rotated.y * strength[1] * colorMultiply.r,
        enabled[0] ? supplied.b * strength[0] * float(taps[1]) : 0.0,
        enabled[1] ? 0.0 : alpha * mask.a);
}
)GLSL";

    engine_runtime_fragment_shader_request_v1_t request{};
    request.struct_size = sizeof(request);
    request.api_version = ENGINE_RUNTIME_FRAGMENT_SHADER_API_VERSION;
    request.fragment_source_utf8 = shader;
    request.foreground = {1, 2, 5, foreground.data(), foreground.size()};
    request.alpha = 0.5f;
    request.color_multiply = 0xff80ffff;
    request.textures = textures;
    request.texture_count = 1;
    request.constants = constants;
    request.constant_count = std::size(constants);
    request.output_pixels_rgba = output[0].data();
    request.output_pixels_size = sizeof(output);
    char error[128]{};
    const auto execute = [&] { return host.execute(host.user_data, &request, error, sizeof(error)); };
    assert(execute() == ENGINE_RESULT_OK);
    ExpectPixel(output[0], {0, 64, 128, 128}, "Artemis named RGBA textures and array uniforms");
    ExpectPixel(output[1], {0, 32, 128, 128}, "Artemis preserves row orientation and padded input stride");

    request.mask = {1, 1, 0, half_mask.data(), half_mask.size()};
    request.texture_count = 0;
    assert(execute() == ENGINE_RESULT_OK);
    ExpectPixel(output[1], {64, 32, 0, 64}, "Artemis refreshes named samplers and provides the mask");
    request.constant_count = 0;
    assert(execute() == ENGINE_RESULT_OK);
    ExpectPixel(output[1], {64, 0, 0, 64}, "Artemis resets absent uniforms on a cached program");

    request.output_pixels_size--;
    assert(execute() == ENGINE_RESULT_INVALID_ARGUMENT && error[0]);
    request.output_pixels_size++;
    request.fragment_source_utf8 = "void main() { invalid; }";
    assert(execute() == ENGINE_RESULT_NOT_SUPPORTED && error[0]);
    ExpectPixel(output[1], {64, 0, 0, 64}, "Invalid Artemis requests preserve the previous output");
    request.fragment_source_utf8 = R"GLSL(
void main() {
    float kernel[2] = float[2](1, 0);
    if (gl_FragCoord.y > 1.0) discard;
    gl_FragColor = vec4(kernel[0]);
}
)GLSL";
    assert(execute() == ENGINE_RESULT_OK);
    ExpectPixel(output[0], {255, 255, 255, 255}, "Artemis supports legacy fragment color and float array syntax");
    ExpectPixel(output[1], {}, "Artemis clears pixels discarded by the shader");
}

void TestAdvhd() {
    const auto gpu = GlesModelGpu::Create(GlesModelGpu::Profile::Advhd);
    assert(gpu && !GlesModelGpu::BatchCallbacks() && !GlesModelGpu::FragmentCallbacks());
    const auto artemis = GlesModelGpu::ArtemisFragmentHost();
    assert(artemis.execute(artemis.user_data, nullptr, nullptr, 0) == ENGINE_RESULT_NOT_SUPPORTED);
    uint64_t filtered = 0;
    std::thread startup([&] {
        GlesModelGpu::Scope scope(gpu.get(), GlesModelGpu::Scope::Access::Startup);
        const auto *bridge = GlesModelGpu::Callbacks();
        const auto *batch = GlesModelGpu::BatchCallbacks();
        assert(scope && bridge && batch && batch->struct_size == sizeof(*batch) &&
               batch->abi_version == TVP_GODOT_GPU_BATCH_CALLBACKS_ABI_VERSION);
        filtered = TestAdvhdFilters(*bridge, *batch);
        TestAdvhdFragments(*bridge, *batch);
        TestAdvhdDrawing(*bridge);
    });
    startup.join();
    GlesModelGpu::Scope scope(gpu.get());
    const auto *bridge = GlesModelGpu::Callbacks();
    assert(scope && bridge && filtered);
    assert(artemis.execute(artemis.user_data, nullptr, nullptr, 0) == ENGINE_RESULT_NOT_SUPPORTED);
    const auto changed = Read<4, 2>(*bridge, filtered);
    ExpectPixel(changed[4], {8, 8, 8, 8}, "Color matrix preserves pixels outside its rectangle");
    ExpectPixel(changed[5], {165, 141, 175, 104}, "Color matrix applies RGBA order and bias");
    ExpectPixel(changed[6], {200, 209, 145, 119}, "Color matrix skips nonfinite coefficients");
    bridge->release_texture(filtered);
    TestAdvhdFragments(*bridge, *GlesModelGpu::BatchCallbacks());
    const auto *saved_fragments = GlesModelGpu::FragmentCallbacks();
    const auto cubism = GlesModelGpu::Create();
    GlesModelGpu::Scope cubism_scope(cubism.get());
    assert(cubism_scope && !GlesModelGpu::FragmentCallbacks());
    const auto *cubism_bridge = GlesModelGpu::Callbacks();
    const auto source = cubism_bridge->create_rgba(1, 1, nullptr, 0);
    const auto target = cubism_bridge->create_rgba(1, 1, nullptr, 0);
    assert(source && target && !saved_fragments->apply_fragment(
        target, &source, 1, "void main() { gl_FragColor = vec4(1.0); }", nullptr, 0));
    cubism_bridge->release_texture(target);
    cubism_bridge->release_texture(source);
}
} // namespace

int main() {
    const auto previous_context = eglGetCurrentContext();
    auto gpu = GlesModelGpu::Create();
    assert(gpu && !GlesModelGpu::Callbacks());
    assert(eglGetCurrentContext() == previous_context);

    std::thread other_thread([&] {
        GlesModelGpu::Scope scope(gpu.get());
        assert(!scope && !GlesModelGpu::Callbacks());
    });
    other_thread.join();

    std::array<uint64_t, 2> startup_textures{};
    constexpr std::array<uint8_t, 4> red{220, 42, 7, 255};
    for (auto &texture : startup_textures) {
        std::thread startup([&] {
            const auto previous = eglGetCurrentContext();
            {
                GlesModelGpu::Scope scope(gpu.get(), GlesModelGpu::Scope::Access::Startup);
                assert(scope && eglGetCurrentContext() != previous);
                TestArtemisFragments();
                texture = GlesModelGpu::Callbacks()->create_rgba(1, 1, red.data(), 4);
                assert(texture);
            }
            assert(eglGetCurrentContext() == previous && !GlesModelGpu::Callbacks());
        });
        startup.join();
    }

    {
        GlesModelGpu::Scope scope(gpu.get());
        assert(scope);
        const auto context = eglGetCurrentContext();
        auto nested_gpu = GlesModelGpu::Create();
        assert(nested_gpu && eglGetCurrentContext() == context);
        {
            GlesModelGpu::Scope nested_scope(nested_gpu.get());
            assert(nested_scope && eglGetCurrentContext() != context);
        }
        assert(eglGetCurrentContext() == context);
        const auto *bridge = GlesModelGpu::Callbacks();
        TestArtemisFragments();

        for (const auto texture : startup_textures) {
            std::array<uint8_t, 4> pixels{};
            assert(bridge->read_rgba(texture, pixels.data(), pixels.size(), 4));
            assert(pixels == red);
            bridge->release_texture(texture);
        }
        constexpr std::array<uint8_t, 4> half_mask{255, 255, 255, 128};
        const auto source = bridge->create_rgba(1, 1, red.data(), 4);
        const auto mask_source = bridge->create_rgba(1, 1, half_mask.data(), 4);
        const auto mask = bridge->create_rgba(4, 4, nullptr, 0);
        const auto target = bridge->create_rgba(4, 4, nullptr, 0);
        assert(source && mask_source && mask && target);

        const tTVPRect left_half(0, 0, 2, 4);
        const tTVPRect center(1, 1, 3, 3);
        const tTVPPointD square[] = {{0, 0}, {4, 0}, {4, 4}, {0, 0}, {4, 4}, {0, 4}};
        const tTVPPointD single_texel[] = {{0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5},
                                          {0.5, 0.5}, {0.5, 0.5}, {0.5, 0.5}};
        assert(bridge->clear_rgba(mask, 0xffffffff, nullptr));
        assert(bridge->draw_triangles(mask, mask_source, 2, &left_half, square, single_texel,
                                      1.0f, TVP_GODOT_GPU_BLEND_MASK_WRITE));
        assert(bridge->draw_masked_triangles(target, source, mask, 2, &center, square, single_texel,
                                             square, 1.0f, 0, false));

        constexpr uint32_t stride = 17;
        std::array<uint8_t, stride * 4> pixels{};
        assert(bridge->read_rgba(target, pixels.data(), pixels.size(), stride));
        const auto channel = [&](int x, int y, int band) { return pixels[y * stride + x * 4 + band]; };
        assert(channel(0, 1, 3) == 0 && channel(1, 0, 3) == 0);
        assert(channel(1, 1, 0) == red[0] && channel(1, 1, 3) == half_mask[3]);
        assert(channel(2, 1, 3) == 0 && channel(1, 2, 3) == half_mask[3]);
        assert(pixels[16] == 0 && pixels[33] == 0);

        assert(bridge->clear_rgba(target, 0, nullptr));
        assert(bridge->draw_masked_triangles(target, source, mask, 2, &center, square, single_texel,
                                             square, 1.0f, 0, true));
        assert(bridge->read_rgba(target, pixels.data(), pixels.size(), stride));
        assert(channel(1, 1, 3) == 255 - half_mask[3] && channel(2, 1, 3) == 255);

        const tTVPRect bottom_right(3, 3, 4, 4);
        assert(bridge->update_rgba(target, red.data(), 4, &bottom_right));
        assert(!bridge->draw_triangles(target, target, 2, nullptr, square, square, 1.0f, 0));
        assert(bridge->read_rgba(target, pixels.data(), pixels.size(), stride));
        assert(channel(3, 3, 0) == red[0] && channel(3, 3, 3) == red[3]);

        for (const auto handle : {target, mask, mask_source, source}) bridge->release_texture(handle);
        assert(!bridge->read_rgba(target, pixels.data(), pixels.size(), stride));
    }
    gpu.reset();
    assert(!GlesModelGpu::Callbacks() && eglGetCurrentContext() == previous_context);
    TestAdvhd();
}
