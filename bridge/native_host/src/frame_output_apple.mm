#include "frame_output_apple_internal.h"
#include "aether/native_host/kirikiri_metal.h"
#include "aether/native_host/metal_provider_gpu.h"
#include "aether/native_host/siglus_metal.h"

#include <limits>
#include <memory>
#include <new>

namespace aether::native_host {
namespace {

static_assert(AETHER_FRAME_OUTPUT_NEAREST == 1 && AETHER_FRAME_OUTPUT_BICUBIC == 8 &&
              AETHER_FRAME_OUTPUT_LANCZOS == 16);

NSString *PresentationShader() {
    return @R"MSL(
#include <metal_stdlib>
using namespace metal;

vertex float4 frame_vertex(uint index [[vertex_id]]) {
    return float4(index == 2 ? 3 : -1, index == 1 ? 3 : -1, 0, 1);
}

float4 cubic_weights(float v) {
    const float v2 = v * v;
    const float v3 = v2 * v;
    return float4(-0.5 * v3 + v2 - 0.5 * v,
                   1.5 * v3 - 2.5 * v2 + 1.0,
                  -1.5 * v3 + 2.0 * v2 + 0.5 * v,
                   0.5 * v3 - 0.5 * v2);
}

float kernel_sinc(float value) {
    const float distance = abs(value);
    if (distance < 0.0001) return 1.0;
    const float angle = 3.14159265359 * distance;
    return sin(angle) / angle;
}

float lanczos_weight(float value) {
    const float distance = abs(value);
    if (distance >= 3.0) return 0.0;
    return kernel_sinc(distance) * kernel_sinc(distance / 3.0);
}

fragment float4 frame_fragment(float4 position [[position]],
                               texture2d<float> source [[texture(0)]],
                               constant uint3 &output [[buffer(0)]]) {
    if (output.x == source.get_width() && output.y == source.get_height()) {
        return float4(source.read(uint2(position.xy)).rgb, 1);
    }
    constexpr sampler nearest_filter(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler linear_filter(coord::normalized, address::clamp_to_edge, filter::linear);
    const float2 uv = position.xy / float2(output.xy);
    if (output.z == 0) return float4(source.sample(linear_filter, uv).rgb, 1);
    if (output.z == 1) return float4(source.sample(nearest_filter, uv).rgb, 1);

    // Match the Godot final presentation kernels using pixel centers and clamped edges.
    const int2 size = int2(source.get_width(), source.get_height());
    const float2 coordinate = uv * float2(size) - 0.5;
    const int2 base = int2(floor(coordinate));
    const float2 fraction = fract(coordinate);
    float3 color = float3(0);
    if (output.z == 8) {
        const float4 wx = cubic_weights(fraction.x);
        const float4 wy = cubic_weights(fraction.y);
        for (int y = 0; y < 4; ++y) {
            for (int x = 0; x < 4; ++x) {
                const int2 tap = clamp(base + int2(x - 1, y - 1), int2(0), size - 1);
                color += source.read(uint2(tap)).rgb * wx[x] * wy[y];
            }
        }
    } else {
        float wx[6], wy[6];
        for (int i = 0; i < 6; ++i) {
            wx[i] = lanczos_weight(float(i - 2) - fraction.x);
            wy[i] = lanczos_weight(float(i - 2) - fraction.y);
        }
        float weight_sum = 0.0;
        for (int y = 0; y < 6; ++y) {
            for (int x = 0; x < 6; ++x) {
                const int2 tap = clamp(base + int2(x - 2, y - 2), int2(0), size - 1);
                const float weight = wx[x] * wy[y];
                color += source.read(uint2(tap)).rgb * weight;
                weight_sum += weight;
            }
        }
        color /= max(weight_sum, 0.0001);
    }
    return float4(clamp(color, 0.0, 1.0), 1);
}
)MSL";
}

bool IsSpatialEnlargement(aether_frame_output_plan plan) {
    constexpr uint32_t maximum_axis = 4096;
    return plan.sampling == AETHER_FRAME_OUTPUT_METALFX_SPATIAL &&
           plan.intermediate.width && plan.intermediate.height &&
           plan.output.width >= plan.intermediate.width &&
           plan.output.height >= plan.intermediate.height &&
           plan.output.width <= maximum_axis && plan.output.height <= maximum_axis &&
           (plan.output.width != plan.intermediate.width || plan.output.height != plan.intermediate.height);
}

bool IsOutputBuffer(CVPixelBufferRef pixels, aether_frame_output_size size) {
    return pixels && size.width && size.height &&
           CVPixelBufferGetPixelFormatType(pixels) == kCVPixelFormatType_32BGRA &&
           CVPixelBufferGetWidth(pixels) == size.width && CVPixelBufferGetHeight(pixels) == size.height;
}

bool ValidSource(const aether_frame_output_source &source) {
    const size_t row = static_cast<size_t>(source.size.width) * 4;
    return source.pixels && row && source.size.height &&
           source.stride_bytes >= row && source.byte_count >= row &&
           source.size.height - 1 <= (source.byte_count - row) / source.stride_bytes;
}

} // namespace

AppleFramePresenter::~AppleFramePresenter() {
    if (cache_) CFRelease(cache_);
}

bool AppleFramePresenter::Initialize(id<MTLCommandQueue> queue) {
    if (!queue) return false;
    auto device = queue.device;
    NSError *error = nil;
    auto library = [device newLibraryWithSource:PresentationShader() options:nil error:&error];
    if (!library) return false;
    auto *descriptor = [MTLRenderPipelineDescriptor new];
    descriptor.vertexFunction = [library newFunctionWithName:@"frame_vertex"];
    descriptor.fragmentFunction = [library newFunctionWithName:@"frame_fragment"];
    descriptor.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
    pipeline_ = [device newRenderPipelineStateWithDescriptor:descriptor error:&error];
    if (!pipeline_ || CVMetalTextureCacheCreate(nullptr, nullptr, device, nullptr, &cache_) != kCVReturnSuccess)
        return false;
    queue_ = queue;
    spatial_available_ = FrameOutputMetalFX::IsAvailable(device);
    return true;
}

bool AppleFramePresenter::Present(id<MTLTexture> source, CVPixelBufferRef target,
                                  aether_frame_output_plan plan) {
    return PresentTexture(source, target, plan, true);
}

void AppleFramePresenter::ConfigureEnhancement(const GameFrameEnhancementSettings &settings) {
    enhancement_active_ = false;
    try {
        enhancement_.Configure(settings);
    } catch (...) {
        enhancement_.Disable();
    }
}

bool AppleFramePresenter::HasEnhancement() const {
    return enhancement_.IsEnabled();
}

bool AppleFramePresenter::PresentTexture(id<MTLTexture> source, CVPixelBufferRef target,
                                         aether_frame_output_plan plan, bool allow_unenhanced) {
    enhancement_active_ = false;
    if (!source || !queue_ || !IsOutputBuffer(target, plan.output) ||
        !plan.intermediate.width || !plan.intermediate.height) return false;
    const uint32_t fallback = aether_frame_output_fallback_sampling(plan.sampling);
    if (fallback != 0 && fallback != AETHER_FRAME_OUTPUT_NEAREST &&
        fallback != AETHER_FRAME_OUTPUT_BICUBIC && fallback != AETHER_FRAME_OUTPUT_LANCZOS) return false;
    CVMetalTextureRef shared = nullptr;
    NSDictionary *attributes = @{(__bridge NSString *)kCVMetalTextureUsage: @(MTLTextureUsageRenderTarget)};
    if (CVMetalTextureCacheCreateTextureFromImage(nullptr, cache_, target,
            (__bridge CFDictionaryRef)attributes, MTLPixelFormatBGRA8Unorm,
            plan.output.width, plan.output.height, 0, &shared) != kCVReturnSuccess) return false;
    const auto texture = CVMetalTextureGetTexture(shared);

    // Flutter reads on a separate queue. A completed MetalFX failure can use
    // a new command buffer and the same destination for the Bicubic pass.
    const bool spatial = spatial_available_ && IsSpatialEnlargement(plan);
    const auto render = [&](bool enhance) {
        return (spatial && Render(source, texture, plan, true, enhance)) ||
               Render(source, texture, plan, false, enhance);
    };
    enhancement_active_ = HasEnhancement() && render(true);
    const bool presented = enhancement_active_ || (allow_unenhanced && render(false));
    CFRelease(shared);
    return presented;
}

bool AppleFramePresenter::PresentRgba(const aether_frame_output_source &source, CVPixelBufferRef target,
                                      aether_frame_output_plan plan) {
    enhancement_active_ = false;
    const bool spatial = spatial_available_ && IsSpatialEnlargement(plan);
    if ((!spatial && !HasEnhancement()) || !ValidSource(source)) return false;
    const auto [width, height] = source.size;
    if (!upload_ || upload_.width != width || upload_.height != height) {
        auto *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:width height:height mipmapped:NO];
        descriptor.storageMode = MTLStorageModeShared;
        descriptor.usage = MTLTextureUsageShaderRead;
        upload_ = [queue_.device newTextureWithDescriptor:descriptor];
    }
    if (!upload_) return false;
    [upload_ replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0
                 withBytes:source.pixels bytesPerRow:source.stride_bytes];
    return PresentTexture(upload_, target, plan, spatial);
}

bool AppleFramePresenter::Render(id<MTLTexture> source, id<MTLTexture> target,
                                aether_frame_output_plan plan, bool spatial, bool enhance) {
    auto commands = [queue_ commandBuffer];
    if (!commands || !target) return false;
    if (enhance) {
        source = enhancement_.Encode(commands, source, plan.intermediate);
        if (!source) return false;
    }
    const auto fallback = aether_frame_output_fallback_sampling(plan.sampling);
    const bool advanced = fallback == AETHER_FRAME_OUTPUT_BICUBIC || fallback == AETHER_FRAME_OUTPUT_LANCZOS;
    if (advanced && (plan.intermediate.width != source.width || plan.intermediate.height != source.height)) {
        if (!intermediate_ || intermediate_.width != plan.intermediate.width ||
            intermediate_.height != plan.intermediate.height) {
            auto *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                width:plan.intermediate.width height:plan.intermediate.height mipmapped:NO];
            descriptor.storageMode = MTLStorageModePrivate;
            descriptor.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
            intermediate_ = [queue_.device newTextureWithDescriptor:descriptor];
        }
        if (!intermediate_ || !EncodeSampling(commands, source, intermediate_, 0)) return false;
        source = intermediate_;
    }
    const bool encoded = spatial ? spatial_.Encode(commands, source, target) :
        EncodeSampling(commands, source, target, fallback);
    if (!encoded) return false;
    [commands commit];
    [commands waitUntilCompleted];
    const bool completed = commands.status == MTLCommandBufferStatusCompleted;
    if (!completed && spatial) spatial_.DisableCurrentConfiguration();
    if (!completed && !spatial && enhance) enhancement_.Disable();
    return completed;
}

bool AppleFramePresenter::EncodeSampling(id<MTLCommandBuffer> commands, id<MTLTexture> source,
                                        id<MTLTexture> target, uint32_t sampling) {
    auto *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    auto encoder = [commands renderCommandEncoderWithDescriptor:pass];
    if (!encoder) return false;

    // Metal aligns a uint3 constant to four uint32_t values.
    const uint32_t output[] = {static_cast<uint32_t>(target.width), static_cast<uint32_t>(target.height), sampling, 0};
    [encoder setRenderPipelineState:pipeline_];
    [encoder setFragmentBytes:output length:sizeof(output) atIndex:0];
    [encoder setFragmentTexture:source atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [encoder endEncoding];
    return true;
}

} // namespace aether::native_host

struct aether_frame_output_apple_renderer {
    std::unique_ptr<aether_frame_output_renderer, decltype(&aether_frame_output_renderer_destroy)>
        cpu{aether_frame_output_renderer_create(), aether_frame_output_renderer_destroy};
    aether::native_host::AppleFramePresenter gpu;
    bool checked_gpu = false;
    bool checked_metal_source = false;
    bool enhancement_active = false;
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
    CVPixelBufferPoolRef metal_pool = nullptr;
    aether_frame_output_size metal_pool_size{};
    ~aether_frame_output_apple_renderer() {
        if (metal_pool) CVPixelBufferPoolRelease(metal_pool);
    }
#endif
};

aether_siglus_metal_frame_status aether::native_host::GetSiglusMetalFrame(
    engine_handle_t engine, const uint64_t *previous_serial, engine_frame_desc_t *frame, uint64_t *texture) {
    if (!engine || !frame || !texture) return AETHER_SIGLUS_METAL_UNAVAILABLE;
    *texture = 0;
    uint64_t serial = 0;
    uint32_t width = 0, height = 0;
    const auto queried = engine_get_godot_native_frame_texture(engine, texture, &width, &height, &serial);
    if (queried != ENGINE_RESULT_OK) return AETHER_SIGLUS_METAL_UNAVAILABLE;
    if (!*texture || (previous_serial && *previous_serial == serial)) return AETHER_SIGLUS_METAL_WAITING;
    if (!width || !height || width > std::numeric_limits<uint32_t>::max() / 4) {
        return AETHER_SIGLUS_METAL_UNAVAILABLE;
    }
    *frame = {};
    frame->struct_size = sizeof(*frame);
    frame->width = width;
    frame->height = height;
    frame->stride_bytes = width * 4;
    frame->pixel_format = ENGINE_PIXEL_FORMAT_RGBA8888;
    frame->frame_serial = serial;
    return AETHER_SIGLUS_METAL_READY;
}

bool aether::native_host::PresentSiglusMetalFrame(uint64_t texture, aether_frame_output_apple_renderer *renderer,
                                                 CVPixelBufferRef destination, aether_frame_output_plan plan) {
    if (!texture || !renderer) return false;
    renderer->enhancement_active = false;
    auto source = (__bridge id<MTLTexture>)reinterpret_cast<void *>(static_cast<uintptr_t>(texture));
    if (!renderer->gpu.Device() && !renderer->checked_metal_source) {
        renderer->checked_metal_source = true;
        renderer->checked_gpu = true;
        renderer->gpu.Initialize([source.device newCommandQueue]);
    }
    if (renderer->gpu.Device() != source.device || !renderer->gpu.Present(source, destination, plan)) return false;
    renderer->enhancement_active = renderer->gpu.EnhancementActive();
    return true;
}

#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
CVPixelBufferRef aether::native_host::CopySiglusMetalFrame(
    uint64_t texture, aether_frame_output_apple_renderer *renderer, aether_frame_output_plan plan,
    aether_siglus_metal_frame_status &status) {
    status = AETHER_SIGLUS_METAL_UNAVAILABLE;
    if (!renderer || !plan.output.width || !plan.output.height) return nullptr;
    const auto [width, height] = plan.output;
    const auto [old_width, old_height] = renderer->metal_pool_size;
    if (!renderer->metal_pool || old_width != width || old_height != height) {
        NSDictionary *attributes = @{
            (__bridge NSString *)kCVPixelBufferWidthKey: @(width),
            (__bridge NSString *)kCVPixelBufferHeightKey: @(height),
            (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        };
        CVPixelBufferPoolRef pool = nullptr;
        if (CVPixelBufferPoolCreate(nullptr, nullptr, (__bridge CFDictionaryRef)attributes, &pool) !=
            kCVReturnSuccess) return nullptr;
        if (renderer->metal_pool) CVPixelBufferPoolRelease(renderer->metal_pool);
        renderer->metal_pool = pool;
        renderer->metal_pool_size = plan.output;
    }
    NSDictionary *limit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @3};
    CVPixelBufferRef buffer = nullptr;
    const auto allocated = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
        nullptr, renderer->metal_pool, (__bridge CFDictionaryRef)limit, &buffer);
    if (allocated == kCVReturnWouldExceedAllocationThreshold) status = AETHER_SIGLUS_METAL_WAITING;
    if (allocated != kCVReturnSuccess) return nullptr;
    if (!PresentSiglusMetalFrame(texture, renderer, buffer, plan)) {
        CVPixelBufferRelease(buffer);
        return nullptr;
    }
    status = AETHER_SIGLUS_METAL_READY;
    return buffer;
}
#endif

void aether::native_host::ConfigureAppleFrameEnhancement(aether_frame_output_apple_renderer *renderer,
                                                         const GameFrameEnhancementSettings &settings) {
    if (!renderer) return;
    renderer->enhancement_active = false;
    renderer->gpu.ConfigureEnhancement(settings);
}

bool aether::native_host::ConfigureAppleFrameEnhancement(aether_frame_output_apple_renderer *renderer,
                                                         bool kirikiri_metal, const char *config_root,
                                                         const char *game_json, const char *app_json) {
    return ConfigureAppleFrameEnhancement(renderer, kirikiri_metal, false, config_root, game_json, app_json);
}

bool aether::native_host::ConfigureAppleFrameEnhancement(aether_frame_output_apple_renderer *renderer,
                                                         bool kirikiri_metal, bool artemis_metal, const char *config_root,
                                                         const char *game_json, const char *app_json) {
    try {
        const auto settings = ResolveGameFrameEnhancementSettings(config_root, game_json, app_json);
        ConfigureAppleFrameEnhancement(renderer, settings);
#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_METAL)
        if (kirikiri_metal) SetKirikiriMetalFrameEnhancement(settings);
#else
        (void)kirikiri_metal;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
        if (artemis_metal) SetArtemisMetalFrameEnhancement(settings);
#else
        (void)artemis_metal;
#endif
        return settings.Requested();
    } catch (...) {
        return false;
    }
}

extern "C" aether_frame_output_apple_renderer *aether_frame_output_apple_renderer_create(void) {
    return new (std::nothrow) aether_frame_output_apple_renderer;
}

extern "C" void aether_frame_output_apple_renderer_destroy(aether_frame_output_apple_renderer *renderer) {
    delete renderer;
}

extern "C" void aether_frame_output_apple_configure_enhancement(aether_frame_output_apple_renderer *renderer,
                                                                const char *game_path) {
    if (!renderer) return;
    try {
        using namespace aether::native_host;
        ConfigureAppleFrameEnhancement(renderer, ReadGameFrameEnhancementSettings(game_path));
    } catch (...) {
        aether::native_host::ConfigureAppleFrameEnhancement(renderer, {});
    }
}

extern "C" bool aether_frame_output_apple_has_enhancement(const aether_frame_output_apple_renderer *renderer) {
    return renderer && renderer->gpu.HasEnhancement();
}

extern "C" bool aether_frame_output_apple_enhancement_active(const aether_frame_output_apple_renderer *renderer) {
    return renderer && renderer->enhancement_active;
}

extern "C" bool aether_frame_output_apple_render(aether_frame_output_apple_renderer *renderer,
                                               const aether_frame_output_source *source, CVPixelBufferRef target,
                                               aether_frame_output_plan plan, bool opaque) {
    using namespace aether::native_host;
    if (!renderer) return false;
    renderer->enhancement_active = false;
    if (!source || !IsOutputBuffer(target, plan.output)) return false;
    if (IsSpatialEnlargement(plan) || renderer->gpu.HasEnhancement()) {
        if (!renderer->checked_gpu) {
            renderer->checked_gpu = true;
            auto device = MTLCreateSystemDefaultDevice();
            if (renderer->gpu.HasEnhancement() || FrameOutputMetalFX::IsAvailable(device))
                renderer->gpu.Initialize([device newCommandQueue]);
        }
        if (renderer->gpu.PresentRgba(*source, target, plan)) {
            renderer->enhancement_active = renderer->gpu.EnhancementActive();
            return true;
        }
    }
    if (CVPixelBufferLockBaseAddress(target, 0) != kCVReturnSuccess) return false;
    const aether_frame_output_target output{static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(target)),
        CVPixelBufferGetDataSize(target), CVPixelBufferGetBytesPerRow(target), plan.output};
    const auto flags = AETHER_FRAME_OUTPUT_BGRA | (opaque ? AETHER_FRAME_OUTPUT_OPAQUE : 0u);
    const bool copied = aether_frame_output_render(renderer->cpu.get(), source, &output, plan, flags);
    CVPixelBufferUnlockBaseAddress(target, 0);
    return copied;
}
