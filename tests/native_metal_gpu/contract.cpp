#include "aether/native_host/metal_provider_gpu.h"

#include <array>
#include <cstring>
#include <iostream>
#include <limits>
#include <stdexcept>

#if defined(AETHER_TEST_METAL_ARTEMIS_FRAGMENTS)
#include "aether/native_host/runtime_session.h"
#include "engine_runtime_provider.h"
#endif

namespace {

using aether::native_host::BeginMetalProviderGpu;
using aether::native_host::EndMetalProviderGpu;
using aether::native_host::MetalProviderGpuCallbacks;
using Pixel = std::array<uint8_t, 4>;
using Quad = std::array<tTVPPointD, 6>;

constexpr uint32_t tvp_alpha = TVP_GODOT_GPU_TRIANGLE_TVP_BLEND | TVP_GODOT_GPU_BLEND_ALPHA;
const tTVPRect one(0, 0, 1, 1);
const tTVPRect two(0, 0, 2, 2);

void Expect(bool condition, const char *message) {
    if (!condition) throw std::runtime_error(message);
}

void ExpectPixel(Pixel actual, Pixel expected, const char *message) {
    if (actual == expected) return;
    std::cerr << message << " (actual";
    for (const auto value : actual) std::cerr << ' ' << static_cast<int>(value);
    std::cerr << ", expected";
    for (const auto value : expected) std::cerr << ' ' << static_cast<int>(value);
    std::cerr << ")\n";
    throw std::runtime_error(message);
}

Quad MakeQuad(double width, double height) {
    // The triangles have opposite winding and share the top-right diagonal.
    return {{{0, 0}, {width, 0}, {0, height}, {width, 0}, {0, height}, {width, height}}};
}

uint64_t Upload(const TVPGodotGpuBridgeCallbacks &gpu, Pixel pixel) {
    const auto texture = gpu.create_rgba(1, 1, &pixel, sizeof(pixel));
    Expect(texture != 0, "Upload one RGBA texel");
    return texture;
}

template <size_t Width, size_t Height>
auto Read(const TVPGodotGpuBridgeCallbacks &gpu, uint64_t texture) {
    std::array<Pixel, Width * Height> pixels{};
    Expect(gpu.read_rgba(texture, pixels.data(), sizeof(pixels), Width * sizeof(Pixel)), "Read Metal RGBA");
    return pixels;
}

void TestBlendModes(const TVPGodotGpuBridgeCallbacks &gpu) {
    const auto source = Upload(gpu, {200, 80, 10, 128});
    const std::array<Pixel, 4> initial{{{40, 90, 130, 150}, {40, 90, 130, 150},
                                        {40, 90, 130, 150}, {40, 90, 130, 150}}};
    const auto positions = MakeQuad(2, 2);
    const auto samples = MakeQuad(1, 1);
    const struct {
        uint32_t mode;
        Pixel pixel;
        const char *label;
    } cases[] = {
        {0, {98, 86, 86, 176}, "Straight source over"},
        {1, {126, 124, 134, 150}, "Additive RGB preserves destination alpha"},
        {2, {38, 74, 99, 150}, "Cubism multiply preserves destination alpha"},
        {TVP_GODOT_GPU_TRIANGLE_SCREEN_ADD_ALPHA, {82, 82, 93, 214}, "Screen with additive alpha"},
        {tvp_alpha, {80, 87, 100, 150}, "TVP fixed-point alpha preserves destination alpha"},
    };
    for (const auto &test : cases) {
        const auto destination = gpu.create_rgba(2, 2, initial.data(), 2 * sizeof(Pixel));
        Expect(destination && gpu.draw_triangles(destination, source, 2, &two,
                   positions.data(), samples.data(), 0.5f, test.mode), test.label);
        for (const auto pixel : Read<2, 2>(gpu, destination)) ExpectPixel(pixel, test.pixel, test.label);
        gpu.release_texture(destination);
    }
    gpu.release_texture(source);
}

void TestArtemisTriangles(const TVPGodotGpuBridgeCallbacks &gpu) {
    const auto quad = MakeQuad(1, 1);
    const auto surface = Upload(gpu, {40, 90, 130, 150});
    const auto layer = Upload(gpu, {200, 80, 10, 128});
    const auto native_layer = Upload(gpu, {100, 40, 5, 128});
    constexpr auto alpha_d = TVP_GODOT_GPU_TRIANGLE_TVP_BLEND | TVP_GODOT_GPU_BLEND_ALPHA_D;
    constexpr auto native_alpha_d = alpha_d | TVP_GODOT_GPU_TRIANGLE_SOURCE_PREMULTIPLIED;
    Expect(gpu.draw_triangles(surface, layer, 2, &one, quad.data(), quad.data(), 0.5f, alpha_d),
           "Artemis composites a translucent straight layer");
    ExpectPixel(Read<1, 1>(gpu, surface)[0], {97, 86, 86, 177}, "Artemis straight alpha-D bytes");
    const Pixel initial{40, 90, 130, 150};
    Expect(gpu.update_rgba(surface, &initial, sizeof(initial), &one), "Reset composition surface");
    Expect(gpu.draw_triangles(surface, native_layer, 2, &one, quad.data(), quad.data(), 0.5f, native_alpha_d),
           "Artemis composites a translucent native layer");
    ExpectPixel(Read<1, 1>(gpu, surface)[0], {97, 86, 86, 177}, "Native layer preserves straight colors");
    Expect(gpu.copy_triangles && gpu.copy_triangles(surface, layer, 2, &one, quad.data(), quad.data()),
           "Artemis triangle copy replaces existing color and alpha");
    ExpectPixel(Read<1, 1>(gpu, surface)[0], {200, 80, 10, 128}, "Triangle copy overwrites translucent texel");
    gpu.release_texture(native_layer);
    gpu.release_texture(layer);
    gpu.release_texture(surface);
}

void TestClipsAndSampling(const TVPGodotGpuBridgeCallbacks &gpu) {
    const std::array<Pixel, 4> colors{{{160, 30, 20, 255}, {20, 170, 30, 255},
                                       {30, 20, 180, 255}, {130, 130, 130, 255}}};
    const Pixel blank{9, 8, 7, 6};
    const std::array<Pixel, 4> initial{blank, blank, blank, blank};
    const auto source = gpu.create_rgba(2, 2, colors.data(), 2 * sizeof(Pixel));
    const auto destination = gpu.create_rgba(2, 2, initial.data(), 2 * sizeof(Pixel));
    const auto positions = MakeQuad(2, 2);
    const tTVPRect clipped(1, -2, 3, 2);
    Expect(source && destination && gpu.draw_triangles(destination, source, 2, &clipped,
               positions.data(), positions.data(), 1, 0), "Draw within an intersected clip");
    const auto pixels = Read<2, 2>(gpu, destination);
    ExpectPixel(pixels[0], blank, "Left column outside clip is preserved");
    ExpectPixel(pixels[1], colors[1], "Top-right texel orientation");
    ExpectPixel(pixels[2], blank, "Bottom-left outside clip is preserved");
    ExpectPixel(pixels[3], colors[3], "Bottom-right texel orientation");

    auto mirrored = positions;
    for (auto &point : mirrored) point.x = 2 - point.x;
    Expect(gpu.draw_triangles(source, source, 2, &two, positions.data(), mirrored.data(), 1, 0),
           "Draw with a shared input and destination handle");
    const auto flipped = Read<2, 2>(gpu, source);
    ExpectPixel(flipped[0], colors[1], "In-place source sampling retains the previous right texel");
    ExpectPixel(flipped[1], colors[0], "In-place source sampling retains the previous left texel");

    const auto target = Upload(gpu, {});
    const auto unit = MakeQuad(1, 1);
    Quad uv;
    uv.fill({90, -10});
    Expect(gpu.draw_triangles(target, source, 2, &one, unit.data(), uv.data(), 1, 0), "Sample beyond edges");
    ExpectPixel(Read<1, 1>(gpu, target)[0], colors[0], "Texel coordinates clamp to the texture edge");

    std::array<tTVPPointD, 64 * 3> triangles;
    triangles.fill({});
    triangles[63 * 3] = {0.50001, 0};
    triangles[63 * 3 + 1] = {2, 0};
    triangles[63 * 3 + 2] = {0.50001, 2};
    std::array<tTVPPointD, 64 * 3> coordinates;
    coordinates.fill({0.5, 0.5});
    Expect(gpu.draw_triangles(target, source, 64, &one, triangles.data(), coordinates.data(), 1, 0),
           "The bridge accepts 64 triangles in one operation");
    ExpectPixel(Read<1, 1>(gpu, target)[0], colors[1], "Coverage tolerance includes a near-edge pixel");

    const std::array<Pixel, 2> alpha{{{255, 0, 0, 0}, {0, 0, 255, 255}}};
    const auto transparent = gpu.create_rgba(2, 1, alpha.data(), 2 * sizeof(Pixel));
    uv.fill({1, 0.5});
    Expect(gpu.clear_rgba(target, 0, &one) && gpu.draw_triangles(target, transparent, 2, &one,
               unit.data(), uv.data(), 1, 0), "Interpolate a transparent source texel");
    ExpectPixel(Read<1, 1>(gpu, target)[0], {0, 0, 255, 128}, "Bilinear sampling does not bleed transparent RGB");

    const std::array<Pixel, 4> minified{{{10, 30, 130, 255}, {0, 255, 0, 255},
                                         {255, 0, 0, 255}, {210, 70, 30, 255}}};
    const auto strip = gpu.create_rgba(4, 1, minified.data(), 4 * sizeof(Pixel));
    const auto span = MakeQuad(4, 1);
    Expect(gpu.draw_triangles(target, strip, 2, &one, unit.data(), span.data(), 1, 0), "Minify an image strip");
    ExpectPixel(Read<1, 1>(gpu, target)[0], {110, 50, 80, 255}, "Minification averages the full sample footprint");

    Quad invalid = unit;
    invalid[0].x = std::numeric_limits<double>::infinity();
    Expect(!gpu.draw_triangles(target, source, 2, &one, invalid.data(), uv.data(), 1, 0) &&
           !gpu.draw_triangles(target, source, 2, &one, unit.data(), uv.data(), 1,
                               TVP_GODOT_GPU_TRIANGLE_SOURCE_PREMULTIPLIED),
           "Invalid geometry and unsupported source modes are rejected");
    Expect(gpu.copy_triangles && !gpu.blend_rect && !gpu.blend_rect3,
           "The table exposes only supported primitives");
}

void TestMasks(const TVPGodotGpuBridgeCallbacks &gpu) {
    const tTVPRect strip(0, 0, 2, 1);
    const auto positions = MakeQuad(2, 1);
    auto mask_coordinates = positions;
    for (auto &point : mask_coordinates) point.x = 2 - point.x;
    Quad source_coordinates;
    source_coordinates.fill({0.5, 0.5});

    const std::array<Pixel, 2> alpha{{{255, 255, 255, 0}, {40, 50, 60, 128}}};
    const auto mask = gpu.create_rgba(2, 1, alpha.data(), 2 * sizeof(Pixel));
    const auto green = Upload(gpu, {40, 230, 30, 255});
    const auto red = Upload(gpu, {210, 70, 20, 200});
    const auto target = gpu.create_rgba(2, 1, nullptr, 0);
    Expect(mask && target && gpu.clear_rgba(target, 0xff1e140a, &strip) &&
           gpu.draw_masked_triangles(target, green, mask, 2, &strip, positions.data(), source_coordinates.data(),
                                     mask_coordinates.data(), 1, 0, true), "Draw a positive ADVHD alpha mask");
    const auto positive = Read<2, 1>(gpu, target);
    ExpectPixel(positive[0], {25, 125, 30, 255}, "Positive masks preserve green and use only mask alpha");
    ExpectPixel(positive[1], {10, 20, 30, 255}, "Independent mirrored mask coordinates preserve the other pixel");

    Expect(gpu.clear_rgba(target, 0xff000000, &strip) &&
           gpu.draw_masked_triangles(target, red, mask, 2, &strip, positions.data(), source_coordinates.data(),
                                     mask_coordinates.data(), 0.5f, 0, false), "Draw an inverse mask with opacity");
    const auto inverse = Read<2, 1>(gpu, target);
    ExpectPixel(inverse[0], {41, 14, 4, 255}, "Inverse coverage multiplies both source alpha and opacity");
    ExpectPixel(inverse[1], {83, 28, 8, 255}, "Transparent inverse mask admits the source at its original alpha");

    Expect(gpu.clear_rgba(target, 0xff000000, &strip) &&
           gpu.draw_masked_triangles(target, green, mask, 2, &strip, positions.data(), source_coordinates.data(),
                                     mask_coordinates.data(), 1, 0, false), "Draw a legacy inverse mask");
    ExpectPixel(Read<2, 1>(gpu, target)[1], {0, 0, 0, 255}, "Legacy inverse masks retain their chroma key");

    const std::array<Pixel, 4> coverage{{{0, 0, 0, 0}, {0, 0, 0, 255}, {0, 0, 0, 255}, {0, 0, 0, 128}}};
    const auto wide_mask = gpu.create_rgba(4, 1, coverage.data(), 4 * sizeof(Pixel));
    const auto unit = MakeQuad(1, 1);
    const auto wide = MakeQuad(4, 1);
    const auto small_target = Upload(gpu, {0, 0, 0, 255});
    Expect(wide_mask && gpu.draw_masked_triangles(small_target, green, wide_mask, 2, &one, unit.data(),
                       source_coordinates.data(), wide.data(), 1, 0, true), "Minify an independent alpha mask");
    ExpectPixel(Read<1, 1>(gpu, small_target)[0], {10, 58, 8, 255}, "Minified masks average edge coverage");
    Expect(!gpu.draw_masked_triangles(target, green, 0, 2, &strip, positions.data(), source_coordinates.data(),
                                      mask_coordinates.data(), 1, 0, true) &&
           !gpu.draw_masked_triangles(target, green, mask, 2, &strip, positions.data(), source_coordinates.data(),
                                      nullptr, 1, 0, true), "Reject absent mask textures and coordinates");

    constexpr uint32_t mask_write = TVP_GODOT_GPU_BLEND_MASK_WRITE;
    Expect(gpu.clear_rgba(mask, 0xffffffff, &strip) &&
           gpu.draw_triangles(mask, green, 2, &one, positions.data(), source_coordinates.data(), 0.5f, mask_write) &&
           gpu.draw_triangles(mask, green, 2, &one, positions.data(), source_coordinates.data(), 0.5f, mask_write),
           "Accumulate two clipped Cubism mask meshes into a white texture");
    const auto accumulated = Read<2, 1>(gpu, mask);
    ExpectPixel(accumulated[0], {255, 255, 255, 63}, "Mask writes accumulate inverse opacity and ignore source color");
    ExpectPixel(accumulated[1], {255, 255, 255, 255}, "Mask writes preserve the unpainted area");
    Expect(gpu.clear_rgba(target, 0xff000000, &strip) &&
           gpu.draw_masked_triangles(target, red, mask, 2, &strip, positions.data(), source_coordinates.data(),
                                     positions.data(), 1, 0, false), "Read back the generated Cubism mask");
    const auto masked = Read<2, 1>(gpu, target);
    ExpectPixel(masked[0], {124, 41, 12, 255}, "Generated mask contributes authored alpha coverage");
    ExpectPixel(masked[1], {0, 0, 0, 255}, "Generated mask clips the unpainted area");
}

Pixel FloatTexel(float value) {
    uint32_t bits;
    static_assert(sizeof(bits) == sizeof(value));
    std::memcpy(&bits, &value, sizeof(bits));
    return {static_cast<uint8_t>(bits), static_cast<uint8_t>(bits >> 8),
            static_cast<uint8_t>(bits >> 16), static_cast<uint8_t>(bits >> 24)};
}

void TestImageFilters(const TVPGodotGpuBridgeCallbacks &gpu, const TVPGodotGpuBatchCallbacks &batches) {
    constexpr uint32_t convolution = TVP_GODOT_GPU_BLEND_CONVOLVE_RGBA;
    constexpr uint32_t color_matrix = TVP_GODOT_GPU_BLEND_COLOR_MATRIX_RGBA;
    const std::array<Pixel, 4> input{{{20, 40, 80, 10}, {60, 100, 140, 50},
                                     {120, 140, 180, 90}, {180, 200, 220, 130}}};
    const auto source = gpu.create_rgba(4, 1, input.data(), 4 * sizeof(Pixel));
    const auto convolved = gpu.create_rgba(4, 2, nullptr, 0);
    const auto transformed = gpu.create_rgba(4, 2, nullptr, 0);
    const tTVPRect source_rect(1, 0, 3, 1);
    const tTVPRect destination_rect(1, 1, 3, 2);
    const tTVPRect kernel_rect(1, 1, 5, 4);
    const tTVPRect coefficients_rect(0, 0, 5, 4);
    const tTVPRect full(0, 0, 4, 2);
    const float nan = std::numeric_limits<float>::quiet_NaN();
    const float infinity = std::numeric_limits<float>::infinity();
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
    const auto token = batches.begin_batch();
    Expect(token && source && convolved && transformed && kernel_texture && matrix_texture &&
           gpu.clear_rgba(convolved, 0x09090909, &full) && gpu.clear_rgba(transformed, 0x08080808, &full) &&
           gpu.blend_rect2(convolved, source, kernel_texture, &destination_rect, &source_rect, &kernel_rect,
                           convolution, 4, 0) &&
           gpu.blend_rect2(transformed, convolved, matrix_texture, &destination_rect, &destination_rect,
                           &coefficients_rect, color_matrix, 0, 0) && batches.end_batch(token),
           "Queue convolution and its dependent color matrix in one GPU batch");
    const auto filtered = Read<4, 2>(gpu, convolved);
    ExpectPixel(filtered[4], {9, 9, 9, 9}, "Convolution preserves pixels outside the destination rectangle");
    ExpectPixel(filtered[5], {110, 130, 165, 80}, "Convolution decodes signed and fractional offsets and RGBA weights");
    ExpectPixel(filtered[6], {150, 175, 200, 110}, "Convolution clamps taps to the source texture edge");
    const auto changed = Read<4, 2>(gpu, transformed);
    ExpectPixel(changed[4], {8, 8, 8, 8}, "Matrix preserves pixels outside the destination rectangle");
    ExpectPixel(changed[5], {165, 141, 175, 104}, "Matrix order, bias, and alpha match the byte-encoded coefficients");
    ExpectPixel(changed[6], {200, 209, 145, 119}, "Matrix consumes the preceding GPU result and skips nonfinite coefficients");
    Expect(!gpu.blend_rect2(source, source, kernel_texture, &source_rect, &source_rect, &kernel_rect,
                           convolution, 4, 0) &&
           !gpu.blend_rect2(convolved, source, kernel_texture, &destination_rect, &source_rect, &kernel_rect,
                           convolution, 0, 0) &&
           !gpu.blend_rect2(convolved, source, kernel_texture, &destination_rect, &source_rect, &kernel_rect,
                           convolution, 65, 0) &&
           !gpu.blend_rect2(transformed, convolved, matrix_texture, &destination_rect, &destination_rect,
                           &kernel_rect, color_matrix, 0, 0), "Validate aliases, tap counts, and filter extents");
}

uint64_t TestBatches(const TVPGodotGpuBridgeCallbacks &gpu, const TVPGodotGpuBatchCallbacks &batch) {
    Expect(batch.struct_size == sizeof(batch) && batch.abi_version == TVP_GODOT_GPU_BATCH_CALLBACKS_ABI_VERSION,
           "Use the existing GPU batch ABI");
    const auto token = batch.begin_batch();
    Expect(token && !batch.begin_batch() && !batch.end_batch(token + 1), "A valid token owns its batch");
    const auto source = Upload(gpu, {200, 80, 10, 128});
    const auto target = gpu.create_rgba(1, 1, nullptr, 4);
    const auto copy = gpu.create_rgba(1, 1, nullptr, 4);
    const auto unit = MakeQuad(1, 1);
    Expect(target && copy && gpu.clear_rgba(target, 0x96825a28, &one) &&
           gpu.draw_triangles(target, source, 2, &one, unit.data(), unit.data(), 0.5f, 0) &&
           gpu.copy_rect(copy, target, &one, &one), "Batch an ordered clear, draw and copy");
    gpu.release_texture(target);
    ExpectPixel(Read<1, 1>(gpu, copy)[0], {98, 86, 86, 176}, "Readback waits for queued writes and retained textures");
    const Pixel replacement{20, 170, 30, 255};
    Expect(gpu.clear_rgba(copy, 0xff000000, &one) && gpu.update_rgba(copy, &replacement, 4, &one) &&
           gpu.draw_triangles(copy, source, 2, &one, unit.data(), unit.data(), 0, 0),
           "An upload waits for prior writes and the batch continues after readback");
    Expect(batch.end_batch(token) && !batch.end_batch(token) && gpu.flush(), "The batch is submitted exactly once");
    ExpectPixel(Read<1, 1>(gpu, copy)[0], replacement, "Ordered upload survives later zero-opacity draws");
    return copy;
}

#if defined(AETHER_TEST_METAL_PROVIDER_FRAGMENTS)
void TestFragments(const MetalProviderGpuCallbacks &callbacks) {
    const auto &gpu = *callbacks.textures;
    const auto &batch = *callbacks.batches;
    Expect(callbacks.fragments && callbacks.fragments->struct_size == sizeof(*callbacks.fragments) &&
           callbacks.fragments->abi_version == TVP_GODOT_GPU_FILTER_CALLBACKS_ABI_VERSION,
           "Expose the existing portable fragment filter ABI");
    const auto apply = callbacks.fragments->apply_fragment;
    const std::array<Pixel, 4> input{{{10, 20, 30, 200}, {50, 60, 70, 220},
                                     {90, 100, 110, 180}, {130, 140, 150, 240}}};
    const auto source = gpu.create_rgba(2, 2, input.data(), 2 * sizeof(Pixel));
    const auto base = Upload(gpu, {20, 40, 60, 80});
    const auto first = gpu.create_rgba(2, 2, nullptr, 0);
    const auto second = gpu.create_rgba(2, 2, nullptr, 0);
    const auto sample = gpu.create_rgba(1, 1, nullptr, 0);
    const char *shader = R"GLSL(
#version 100
precision mediump float;
uniform sampler2D texture1;
uniform sampler2D texture0;
uniform vec4 parameters[8];
varying vec2 resultCoord0;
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
    const auto token = batch.begin_batch();
    Expect(token && first && second && source && apply(first, textures.data(), 2, shader, parameters.data(), 32),
           "Compile and submit an actual two-source GLSL shader to Metal");
    textures.front() = first;
    parameters.front() = 1;
    parameters.back() = 1;
    Expect(apply(second, textures.data(), 2, shader, parameters.data(), 32) && batch.end_batch(token),
           "Run the cached pipeline with new uniforms and the preceding texture result");
    const auto pixels = Read<2, 2>(gpu, second);
    ExpectPixel(pixels[0], {40, 40, 10, 100}, "Shader binds by source name and copies uniforms into the batch");
    ExpectPixel(pixels[2], {120, 120, 90, 90}, "Fragment UV orientation matches the source texture rows");

    const char *resize = R"GLSL(
uniform sampler2D texture0;
varying vec2 resultCoord0;
void main() { gl_FragColor = texture2D(texture0, resultCoord0); }
)GLSL";
    Expect(apply(sample, &source, 1, resize, nullptr, 0), "Resize using normalized fragment coordinates");
    ExpectPixel(Read<1, 1>(gpu, sample)[0], {70, 80, 90, 210}, "Fragment sampling is linear across all RGBA channels");
    const char *missing = R"GLSL(
uniform sampler2D texture7;
uniform vec4 parameters[8];
void main() { gl_FragColor = texture2D(texture7, vec2(0.0)) + parameters[7]; }
)GLSL";
    Expect(apply(sample, &source, 1, missing, parameters.data(), 1), "Handle absent numbered input with an opaque texel");
    ExpectPixel(Read<1, 1>(gpu, sample)[0], {0, 0, 0, 255}, "Missing textures and unused uniform values have stable defaults");
    parameters[0] = std::numeric_limits<float>::infinity();
    Expect(!apply(source, &source, 1, shader, nullptr, 0) &&
           !apply(sample, &source, 1, "void main() { invalid; }", nullptr, 0) &&
           !apply(sample, &source, 1, shader, parameters.data(), 32) &&
           !apply(sample, &source, 1, shader, nullptr, 1) &&
           !apply(sample, &source, 9, shader, nullptr, 0),
           "Reject output aliases, failed shaders, nonfinite uniforms, and invalid argument counts");
}
#endif

#if defined(AETHER_TEST_METAL_ARTEMIS_FRAGMENTS)
void TestArtemisFragmentScope() {
    struct Observation {
        int creates = 0;
        bool got_shader = false;
        bool got_private_descriptor = false;
    };
    static Observation observed;
    static const auto provider = [] {
        engine_runtime_provider_v1_t fixture{};
        fixture.struct_size = sizeof(fixture);
        fixture.api_version = ENGINE_RUNTIME_PROVIDER_API_VERSION;
        fixture.runtime_id_utf8 = "fragment-scope-fixture";
        fixture.display_name_utf8 = "Unrelated fixture provider";
        fixture.probe = [](void *, const char *) { return 100; };
        fixture.create = [](void *, const engine_runtime_host_v1_t *host,
                            const engine_create_desc_t *description, void **runtime) {
            ++observed.creates;
            observed.got_shader |= host->reserved_ptr[0] != nullptr;
            observed.got_private_descriptor |= description->reserved_u64[1] != 0 || description->reserved_ptr[1] != nullptr;
            *runtime = &observed;
            return ENGINE_RESULT_OK;
        };
        fixture.destroy = [](void *) {};
        fixture.open_game = [](void *, const char *, const char *) { return ENGINE_RESULT_OK; };
        fixture.tick = [](void *, uint32_t) { return ENGINE_RESULT_OK; };
        return fixture;
    }();
    Expect(engine_register_runtime_provider(&provider) == ENGINE_RESULT_OK, "Register unrelated provider");
    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    const engine_option_t runtime{"runtime", "fragment-scope-fixture"};
    {
        aether::native_host::RuntimeSession session;
        Expect(session.Create(description, "kirikiri") == ENGINE_RESULT_OK &&
               engine_set_option(session.handle(), &runtime) == ENGINE_RESULT_OK &&
               engine_open_game(session.handle(), ".", nullptr) == ENGINE_RESULT_OK,
               "Open unrelated provider through the same Flutter handle path");
    }
    engine_handle_t unrelated{};
    Expect(engine_create(&description, &unrelated) == ENGINE_RESULT_OK &&
           engine_set_option(unrelated, &runtime) == ENGINE_RESULT_OK &&
           engine_open_game(unrelated, ".", nullptr) == ENGINE_RESULT_OK &&
           engine_destroy(unrelated) == ENGINE_RESULT_OK, "Open an ordinary ABI handle after Flutter");
    Expect(observed.creates == 2 && !observed.got_shader && !observed.got_private_descriptor,
           "Neither unrelated provider receives the Artemis callback or the private descriptor");
    std::cout << "Artemis fragment callback scope contract passed\n";
}
#endif

} // namespace

int main() {
    try {
        MetalProviderGpuCallbacks callbacks;
        Expect(BeginMetalProviderGpu(callbacks) && callbacks.textures && callbacks.batches,
               "Initialize a real Metal device and compile the triangle pipeline");
        MetalProviderGpuCallbacks overlapping;
        Expect(!BeginMetalProviderGpu(overlapping), "A provider GPU session cannot displace another session");
        TestBlendModes(*callbacks.textures);
        TestArtemisTriangles(*callbacks.textures);
        TestClipsAndSampling(*callbacks.textures);
        TestMasks(*callbacks.textures);
        TestImageFilters(*callbacks.textures, *callbacks.batches);
        const auto old_handle = TestBatches(*callbacks.textures, *callbacks.batches);
#if defined(AETHER_TEST_METAL_PROVIDER_FRAGMENTS)
        TestFragments(callbacks);
#else
        Expect(!callbacks.fragments, "The fragment table is absent when the compiler feature is off");
#endif
        EndMetalProviderGpu();
        Expect(!callbacks.textures->flush() && !callbacks.batches->begin_batch(), "Callbacks stop after session close");
        Expect(BeginMetalProviderGpu(callbacks), "A fresh provider GPU session opens");
        const auto new_handle = Upload(*callbacks.textures, {});
        Pixel pixel{};
        Expect(new_handle != old_handle && !callbacks.textures->read_rgba(old_handle, &pixel, 4, 4),
               "A new GPU session never reuses a previous texture handle");
        EndMetalProviderGpu();
#if defined(AETHER_TEST_METAL_ARTEMIS_FRAGMENTS)
        TestArtemisFragmentScope();
#endif
        std::cout << "Metal provider GPU pixel and batch contracts passed\n";
        return 0;
    } catch (const std::exception &error) {
        EndMetalProviderGpu();
        std::cerr << error.what() << '\n';
        return 1;
    }
}
