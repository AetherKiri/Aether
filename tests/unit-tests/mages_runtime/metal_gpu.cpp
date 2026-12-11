#include "mages_metal_gpu.h"
#include "host_shaders.h"

#include <algorithm>
#include <array>
#include <cstdio>
#include <stdexcept>
#include <vector>

namespace {
namespace shaders = Impacto::Host::Shaders;

constexpr uint32_t kWidth = 16;
constexpr uint32_t kHeight = 12;
constexpr uint32_t kFrameStride = (kWidth + 1) * 4;
using Pixel = std::array<uint8_t, 4>;

void Require(bool ok, const char *stage) {
    if (!ok) throw std::runtime_error(stage);
}

struct Frame {
    std::vector<uint8_t> data = std::vector<uint8_t>(kFrameStride * kHeight, 99);

    Pixel At(uint32_t x, uint32_t y) const {
        Pixel result;
        std::copy_n(data.data() + y * kFrameStride + x * 4, result.size(), result.begin());
        return result;
    }
};

void Expect(Pixel actual, Pixel expected, const char *stage) {
    if (actual == expected) return;
    std::fprintf(stderr, "%s: got RGBA (%u,%u,%u,%u), expected (%u,%u,%u,%u)\n",
        stage, actual[0], actual[1], actual[2], actual[3],
        expected[0], expected[1], expected[2], expected[3]);
    throw std::runtime_error(stage);
}

void Exercise(const impacto_host_gpu_callbacks_t &gpu) {
    const uint64_t batch = gpu.begin_batch();
    Require(batch != 0, "start command batch");

    // Distinguishable padded rows exercise blit upload and readback strides.
    const std::array<uint8_t, 24> source_pixels{
        208, 64, 32, 128, 208, 64, 32, 128, 0, 0, 0, 0,
        255, 255, 255, 255, 255, 255, 255, 255, 0, 0, 0, 0,
    };
    const uint64_t source = gpu.create_rgba(2, 2, source_pixels.data(), 12);
    const uint64_t target = gpu.create_rgba(kWidth, kHeight, nullptr, 0);
    const uint64_t copy = gpu.create_rgba(kWidth, kHeight, nullptr, 0);
    Require(source && target && copy, "allocate input and frame textures");
    Require(gpu.clear_rgba(target, 0x20304080) != 0, "clear RGBA color");
    Frame frame;
    Require(gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride) != 0,
        "read frame mid-batch");
    Expect(frame.At(0, 0), {32, 48, 64, 128}, "RGBA clear channel order");
    Require(frame.data[kWidth * 4] == 99, "readback preserves destination padding");
    Require(gpu.clear_rgba(target, 0) != 0, "clear frame for sprite");

    std::array<float, 30> vertices{
        -1, -1, 0.25f, 0.25f, 1, 1, 1, 1, 0, 0,
         3, -1, 0.25f, 0.25f, 1, 1, 1, 1, 0, 0,
        -1,  3, 0.25f, 0.25f, 1, 1, 1, 1, 0, 0,
    };
    std::array<float, 80> uniforms{};
    for (const size_t matrix : {0, 16, 32}) {
        for (size_t component = 0; component < 4; ++component) {
            uniforms[matrix + component * 5] = 1;
        }
    }
    impacto_host_gpu_draw_t draw{};
    draw.struct_size = sizeof(draw);
    draw.target = target;
    std::fill_n(draw.textures, 4, source);
    draw.vertex_source = shaders::Sprite_vert;
    draw.fragment_source = shaders::Sprite_frag;
    draw.vertices = vertices.data();
    draw.vertex_count = 3;
    draw.vertex_float_count = vertices.size();
    draw.uniforms = uniforms.data();
    draw.uniform_bytes = sizeof(uniforms);
    draw.clip[0] = 2;
    draw.clip[1] = 1;
    draw.clip[2] = 5;
    draw.clip[3] = 4;

    Require(gpu.draw(&draw) != 0, "draw canonical sprite");
    Require(gpu.copy_rgba(copy, target, kWidth, kHeight) != 0, "copy published color");
    Require(gpu.end_batch(batch) != 0, "submit engine batch");
    Require(gpu.read_rgba(copy, frame.data.data(), frame.data.size(), kFrameStride) != 0,
        "read published color");
    Expect(frame.At(3, 2), {104, 32, 16, 128}, "sprite opacity");
    Expect(frame.At(1, 2), {0, 0, 0, 0}, "left scissor");
    Expect(frame.At(3, 5), {0, 0, 0, 0}, "top-down scissor");

    // Sample the draw target. The original color must be snapshotted first.
    draw.textures[0] = target;
    draw.blend = 3;
    uniforms[13 * 4] = 0.125f;
    for (size_t i = 0; i < vertices.size(); i += 10) {
        vertices[i + 2] = 3.5f / kWidth;
        vertices[i + 3] = 2.5f / kHeight;
    }
    Require(gpu.draw(&draw) != 0, "draw with framebuffer alias");
    Require(gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride) != 0, "read alias result");
    Expect(frame.At(3, 2), {136, 32, 16, 128}, "framebuffer alias uses original color");

    const std::array<uint8_t, 16> coverage{
        255, 255, 255, 255, 255, 255, 255, 255,
        255, 255, 255, 255, 255, 255, 255, 255,
    };
    Require(gpu.update_rgba(source, coverage.data(), 8) != 0, "upload font coverage");
    draw.textures[0] = source;
    draw.vertex_source = shaders::EdgeDetectedSingleSheetFont_vert;
    draw.fragment_source = shaders::EdgeDetectedSingleSheetFont_frag;
    uniforms[15 * 4] = uniforms[15 * 4 + 1] = 2;
    uniforms[16 * 4] = 1;
    uniforms[16 * 4 + 1] = uniforms[16 * 4 + 2] = 0.5f;
    for (size_t i = 0; i < vertices.size(); i += 10) {
        vertices[i + 2] = vertices[i + 3] = 0.5f;
        vertices[i + 4] = 0.25f;
        vertices[i + 5] = 0.5f;
        vertices[i + 6] = 0.75f;
    }
    draw.depth_test = draw.depth_write = draw.clear_depth = 1;
    uniforms[14] = -0.5f;
    Require(gpu.draw(&draw) != 0, "draw canonical font into depth attachment");
    draw.clear_depth = 0;
    uniforms[14] = 0.5f;
    for (size_t i = 0; i < vertices.size(); i += 10) vertices[i + 4] = 1;
    Require(gpu.draw(&draw) != 0, "submit obscured font behind retained depth");
    Require(gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride) != 0, "read font");
    Expect(frame.At(3, 2), {64, 128, 191, 255}, "font coverage and depth occlusion");
    draw.clear_depth = 1;
    Require(gpu.draw(&draw) != 0, "clear retained depth");
    Require(gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride) != 0, "read depth clear");
    Expect(frame.At(3, 2), {255, 128, 191, 255}, "font depth clear");

    // A 3D material exercises the canonical 16-float vertices, model
    // uniform block and render-state transitions away from the sprite pass.
    const std::array<float, 48> model_vertices{
        -1, -1, 0, 0, 0, 1, 0.5f, 0.5f, 0, 0, 0, 0, 1, 0, 0, 0,
         3, -1, 0, 0, 0, 1, 0.5f, 0.5f, 0, 0, 0, 0, 1, 0, 0, 0,
        -1,  3, 0, 0, 0, 1, 0.5f, 0.5f, 0, 0, 0, 0, 1, 0, 0, 0,
    };
    std::array<float, 560> model_uniforms{};
    for (size_t component = 0; component < 4; ++component) model_uniforms[component * 5] = 1;
    draw.vertices = model_vertices.data();
    draw.vertex_float_count = model_vertices.size();
    draw.uniforms = model_uniforms.data();
    draw.uniform_bytes = sizeof(model_uniforms);
    draw.vertex_source = shaders::ModelBackground0_vert;
    draw.fragment_source = shaders::ModelBackground0_frag;
    draw.depth_test = draw.depth_write = draw.clear_depth = 0;
    draw.cull = 1;
    Require(gpu.draw(&draw) != 0, "draw canonical 3D material");
    Require(gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride) != 0, "read 3D material");
    const auto back_cull = frame.At(3, 2);
    draw.cull = 2;
    Require(gpu.draw(&draw) != 0, "draw 3D material with opposite culling");
    Require(gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride) != 0, "read culled material");
    const Pixel previous{255, 128, 191, 255};
    const Pixel model{255, 255, 255, 255};
    Expect(back_cull, previous, "model back-face culling");
    Expect(frame.At(3, 2), model, "model front-face culling");

    gpu.release_texture(source);
    gpu.release_texture(target);
    gpu.release_texture(copy);
    Require(!gpu.read_rgba(target, frame.data.data(), frame.data.size(), kFrameStride),
        "released texture is unavailable");
}

}  // namespace

int main() {
    try {
        const auto *gpu = aetherkiri::mages::MetalGpuCallbacks();
        Require(gpu != nullptr, "create Metal device, queue, and shader library");
        Exercise(*gpu);
        std::puts("MAGES Metal GPU: sprite, font, 3D, depth, framebuffer alias and readback passed");
        return 0;
    } catch (const std::exception &error) {
        std::fprintf(stderr, "MAGES Metal GPU: %s\n", error.what());
        return 1;
    }
}
