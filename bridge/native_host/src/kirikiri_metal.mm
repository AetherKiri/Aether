#include "aether/native_host/kirikiri_metal.h"
#include "aether/native_host/metal_provider_gpu.h"

#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_METAL) || defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)

#import <Metal/Metal.h>

#include "frame_output_apple_internal.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <unordered_map>

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
#include "metal_provider_shaders.h"
#endif
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
#include "metal_provider_fragment.h"
#endif

namespace aether::native_host {
namespace {

bool IsValidRegion(id<MTLTexture> texture, const tTVPRect *rect) {
    return texture && rect && rect->left >= 0 && rect->top >= 0 &&
           rect->right > rect->left && rect->bottom > rect->top &&
           static_cast<NSUInteger>(rect->right) <= texture.width &&
           static_cast<NSUInteger>(rect->bottom) <= texture.height;
}

MTLRegion Region(const tTVPRect &rect) {
    return MTLRegionMake2D(rect.left, rect.top, rect.get_width(), rect.get_height());
}

bool Complete(id<MTLCommandBuffer> commands) {
    if (!commands) return false;
    [commands commit];
    [commands waitUntilCompleted];
    return commands.status == MTLCommandBufferStatusCompleted;
}

MTLRenderPassDescriptor *ColorPass(id<MTLTexture> target, MTLLoadAction action) {
    auto *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = action;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    return pass;
}

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
uint32_t ArtemisImageStride(const engine_runtime_shader_image_v1_t &image) {
    return image.stride_bytes ? image.stride_bytes : image.width * 4;
}
#endif

// Both callback tables own their textures and command queues. KiriKiri runs
// the immediate operations and can fall back to its software renderer.
class Renderer {
public:
    ~Renderer() {
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
        if (presentation_pool_) CFRelease(presentation_pool_);
#endif
    }

    bool Initialize() {
        return InitializeDevice() && InitializePresentation();
    }

    bool InitializePresentation() { return presentation_.Initialize(queue_); }

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    bool InitializeProvider() {
        if (!InitializeDevice()) return false;
        NSError *error = nil;
        auto *options = [MTLCompileOptions new];
        options.fastMathEnabled = NO;
        auto library = [device_ newLibraryWithSource:MetalProviderShader() options:options error:&error];
        if (!library) return false;
        triangles_ = [device_ newComputePipelineStateWithFunction:[library newFunctionWithName:@"draw_triangles"]
                                                            error:&error];
        image_filter_ = [device_ newComputePipelineStateWithFunction:[library newFunctionWithName:@"filter_image"]
                                                               error:&error];
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
        if (!InitializeFragments(library)) return false;
#endif
        return triangles_ && image_filter_;
    }

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
    bool InitializeArtemisFragments() {
        if (!InitializeDevice()) return false;
        auto *options = [MTLCompileOptions new];
        options.fastMathEnabled = NO;
        auto library = [device_ newLibraryWithSource:MetalProviderShader() options:options error:nil];
        return library && InitializeFragments(library);
    }
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
    bool InitializeFragments(id<MTLLibrary> library) {
        fragment_vertex_ = [library newFunctionWithName:@"fragment_vertex"];
        auto *sampler = [MTLSamplerDescriptor new];
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
        fragment_sampler_ = [device_ newSamplerStateWithDescriptor:sampler];
        auto *texture = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:1 height:1 mipmapped:NO];
        texture.storageMode = MTLStorageModeShared;
        texture.usage = MTLTextureUsageShaderRead;
        fragment_missing_input_ = [device_ newTextureWithDescriptor:texture];
        if (!fragment_vertex_ || !fragment_sampler_ || !fragment_missing_input_) return false;
        const std::array<uint8_t, 4> black{0, 0, 0, 255};
        [fragment_missing_input_ replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0
                                    withBytes:black.data() bytesPerRow:black.size()];
        return true;
    }
#endif

    bool DrawTriangles(uint64_t dst, uint64_t src, uint32_t count, const tTVPRect *clip,
                       const tTVPPointD *positions, const tTVPPointD *samples,
                       float opacity, uint32_t mode, uint64_t mask = 0,
                       const tTVPPointD *mask_points = nullptr, bool positive_mask = false) {
        constexpr uint32_t max_triangles = 64;
        constexpr uint32_t tvp_alpha = TVP_GODOT_GPU_TRIANGLE_TVP_BLEND | TVP_GODOT_GPU_BLEND_ALPHA;
        constexpr uint32_t tvp_alpha_d = TVP_GODOT_GPU_TRIANGLE_TVP_BLEND | TVP_GODOT_GPU_BLEND_ALPHA_D;
        constexpr uint32_t source_over = 0;
        constexpr uint32_t additive = 1;
        constexpr uint32_t multiply = 2;
        constexpr uint32_t mask_write = TVP_GODOT_GPU_BLEND_MASK_WRITE;
        const auto blend = mode & ~TVP_GODOT_GPU_TRIANGLE_SOURCE_PREMULTIPLIED;
        const bool fixed_alpha = blend == tvp_alpha || blend == tvp_alpha_d;
        if (blend != mode && !fixed_alpha) return false;
        if (blend != source_over && blend != additive && blend != multiply && blend != mask_write &&
            blend != TVP_GODOT_GPU_TRIANGLE_SCREEN_ADD_ALPHA && blend != kMetalProviderCopyTriangles && !fixed_alpha) {
            return false;
        }
        auto target = Texture(dst);
        auto source = Texture(src);
        auto mask_texture = Texture(mask);
        if (!target || !source || !clip || !positions || !samples || !std::isfinite(opacity) ||
            !count || count > max_triangles || clip->right <= clip->left || clip->bottom <= clip->top ||
            (mask_points && (!mask_texture || fixed_alpha || blend == mask_write || blend == kMetalProviderCopyTriangles))) {
            return false;
        }
        std::array<std::array<float, 4>, max_triangles * 3> vertices;
        std::array<std::array<float, 2>, max_triangles * 3> mask_coordinates;
        float min_x = static_cast<float>(clip->right);
        float min_y = static_cast<float>(clip->bottom);
        float max_x = static_cast<float>(clip->left);
        float max_y = static_cast<float>(clip->top);
        for (uint32_t i = 0; i < count * 3; ++i) {
            auto &vertex = vertices[i];
            vertex = {static_cast<float>(positions[i].x), static_cast<float>(positions[i].y),
                      static_cast<float>(samples[i].x), static_cast<float>(samples[i].y)};
            if (std::any_of(vertex.begin(), vertex.end(), [](float value) { return !std::isfinite(value); })) {
                return false;
            }
            if (mask_points) {
                auto &mask_coordinate = mask_coordinates[i];
                mask_coordinate = {static_cast<float>(mask_points[i].x), static_cast<float>(mask_points[i].y)};
                if (!std::isfinite(mask_coordinate[0]) || !std::isfinite(mask_coordinate[1])) return false;
            }
            min_x = std::min(min_x, vertex[0]);
            min_y = std::min(min_y, vertex[1]);
            max_x = std::max(max_x, vertex[0]);
            max_y = std::max(max_y, vertex[1]);
        }

        const auto x = std::max(ClampCoordinate(std::floor(min_x - 0.25f), target.width),
                                ClampCoordinate(clip->left, target.width));
        const auto y = std::max(ClampCoordinate(std::floor(min_y - 0.25f), target.height),
                                ClampCoordinate(clip->top, target.height));
        const auto right = std::min(ClampCoordinate(std::ceil(max_x + 0.25f), target.width),
                                    ClampCoordinate(clip->right, target.width));
        const auto bottom = std::min(ClampCoordinate(std::ceil(max_y + 0.25f), target.height),
                                     ClampCoordinate(clip->bottom, target.height));
        if (right <= x || bottom <= y) return true;
        const uint32_t width = right - x;
        const uint32_t height = bottom - y;
        if (!EnsureScratch(width, height)) return false;

        // MSL uint2 members use eight-byte alignment, independently of the CPU's uint32_t alignment.
        const struct alignas(8) {
            uint32_t origin[2];
            uint32_t extent[2];
            uint32_t count;
            uint32_t opacity;
            uint32_t mode;
            uint32_t mask_polarity;
        } params{{x, y}, {width, height}, count,
                 static_cast<uint32_t>(std::round(std::clamp(opacity, 0.0f, 1.0f) * 255.0f)), mode,
                 mask_points ? (positive_mask ? 1u : 2u) : 0u};
        static_assert(sizeof(params) == 32);

        auto commands = Commands();
        auto compute = [commands computeCommandEncoder];
        if (!compute) return false;
        [compute setComputePipelineState:triangles_];
        [compute setBytes:vertices.data() length:count * 3 * sizeof(vertices[0]) atIndex:0];
        [compute setBytes:&params length:sizeof(params) atIndex:1];
        if (mask_points) {
            [compute setBytes:mask_coordinates.data() length:count * 3 * sizeof(mask_coordinates[0]) atIndex:2];
        } else {
            const std::array<float, 2> unused{};
            [compute setBytes:unused.data() length:sizeof(unused) atIndex:2];
        }
        [compute setTexture:source atIndex:0];
        [compute setTexture:target atIndex:1];
        [compute setTexture:scratch_ atIndex:2];
        [compute setTexture:mask_texture ?: source atIndex:3];
        [compute dispatchThreads:MTLSizeMake(width, height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [compute endEncoding];
        // Keep the source and the previous destination available throughout
        // the dispatch, including for in-place source sampling.
        auto blit = [commands blitCommandEncoder];
        if (!blit) return false;
        [blit copyFromTexture:scratch_ sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                   sourceSize:MTLSizeMake(width, height, 1)
                    toTexture:target destinationSlice:0 destinationLevel:0
            destinationOrigin:MTLOriginMake(x, y, 0)];
        [blit endEncoding];
        return Submit(commands);
    }

    bool FilterImage(uint64_t dst, uint64_t src, uint64_t coefficients, const tTVPRect *destination_rect,
                     const tTVPRect *source_rect, const tTVPRect *coefficients_rect, uint32_t mode, int opacity) {
        const bool convolve = mode == TVP_GODOT_GPU_BLEND_CONVOLVE_RGBA;
        if (convolve ? opacity < 1 || opacity > 64 : mode != TVP_GODOT_GPU_BLEND_COLOR_MATRIX_RGBA || opacity != 0) {
            return false;
        }
        auto target = Texture(dst);
        auto source = Texture(src);
        auto kernel = Texture(coefficients);
        if (dst == src || dst == coefficients || !IsValidRegion(target, destination_rect) ||
            !IsValidRegion(source, source_rect) || !IsValidRegion(kernel, coefficients_rect) ||
            destination_rect->get_width() != source_rect->get_width() ||
            destination_rect->get_height() != source_rect->get_height() ||
            coefficients_rect->get_width() != (convolve ? opacity : 5) ||
            coefficients_rect->get_height() != (convolve ? 3 : 4)) return false;

        const struct alignas(8) {
            std::array<uint32_t, 2> destination_origin;
            std::array<uint32_t, 2> source_origin;
            std::array<uint32_t, 2> coefficients_origin;
            std::array<uint32_t, 2> extent;
            uint32_t taps;
        } params{Origin(*destination_rect), Origin(*source_rect), Origin(*coefficients_rect),
                 {static_cast<uint32_t>(destination_rect->get_width()),
                  static_cast<uint32_t>(destination_rect->get_height())}, static_cast<uint32_t>(opacity)};
        static_assert(sizeof(params) == 40);
        auto commands = Commands();
        auto compute = [commands computeCommandEncoder];
        if (!compute) return false;
        [compute setComputePipelineState:image_filter_];
        [compute setBytes:&params length:sizeof(params) atIndex:0];
        [compute setTexture:source atIndex:0];
        [compute setTexture:kernel atIndex:1];
        [compute setTexture:target atIndex:2];
        [compute dispatchThreads:MTLSizeMake(params.extent[0], params.extent[1], 1)
             threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        [compute endEncoding];
        return Submit(commands);
    }
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
    bool ApplyFragment(uint64_t dst, const uint64_t *sources, uint32_t source_count,
                       const char *fragment_utf8, const float *constants, uint32_t constant_count) {
        constexpr uint32_t max_source_bytes = 256 * 1024;
        constexpr uint32_t max_sources = 8;
        std::array<float, 32> values{};
        if (!sources || source_count == 0 || source_count > max_sources || !fragment_utf8 ||
            constant_count > values.size() || (constant_count && !constants)) return false;
        const size_t fragment_size = strnlen(fragment_utf8, max_source_bytes + 1u);
        if (fragment_size == 0 || fragment_size > max_source_bytes) return false;
        auto target = Texture(dst);
        if (!target) return false;
        std::array<id<MTLTexture>, max_sources> inputs{};
        for (uint32_t i = 0; i < source_count; ++i) {
            inputs[i] = Texture(sources[i]);
            if (!inputs[i] || sources[i] == dst) return false;
        }
        for (uint32_t i = 0; i < constant_count; ++i) {
            if (!std::isfinite(constants[i])) return false;
            values[i] = constants[i];
        }
        const auto *pipeline = FindOrCompileFragment(std::string(fragment_utf8, fragment_size));
        return pipeline && DrawFragment(*pipeline, target, inputs, values.data(), sizeof(values), MTLLoadActionDontCare);
    }
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
    engine_result_t ApplyArtemisFragment(const engine_runtime_fragment_shader_request_v1_t &request,
                                         const std::string &source) {
        const auto *pipeline = FindOrCompileArtemisFragment(source);
        if (!pipeline) return ENGINE_RESULT_NOT_SUPPORTED;
        const auto width = request.foreground.width;
        const auto height = request.foreground.height;
        auto target = NewRgbaTexture(width, height, MTLTextureUsageRenderTarget);
        if (!target) return ENGINE_RESULT_INTERNAL_ERROR;
        std::array<id<MTLTexture>, kMetalArtemisSamplerCount> inputs{};
        for (uint32_t i = 0; i < pipeline->layout.textures.size(); ++i) {
            if ((pipeline->renderer.texture_mask & (1u << i)) == 0) continue;
            const auto *image = ResolveArtemisTexture(request, pipeline->layout.textures[i]);
            if (!image || !image->pixels_rgba) continue;
            inputs[i] = NewRgbaTexture(image->width, image->height, MTLTextureUsageShaderRead);
            if (!inputs[i]) return ENGINE_RESULT_INTERNAL_ERROR;
            [inputs[i] replaceRegion:MTLRegionMake2D(0, 0, image->width, image->height)
                         mipmapLevel:0 withBytes:image->pixels_rgba bytesPerRow:ArtemisImageStride(*image)];
        }
        const auto constants = PackMetalArtemisUniforms(pipeline->layout, request);
        if (!DrawFragment(pipeline->renderer, target, inputs, constants.data(), constants.size(),
                          MTLLoadActionClear) || !Flush()) {
            return ENGINE_RESULT_INTERNAL_ERROR;
        }
        [target getBytes:request.output_pixels_rgba bytesPerRow:width * 4
              fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
        return ENGINE_RESULT_OK;
    }
#endif

    bool Create(uint64_t handle, uint32_t width, uint32_t height, const void *pixels, uint32_t stride) {
        // Metal 2D textures on supported Macs are at most 16384 pixels per side.
        if (!width || !height || width > 16384 || height > 16384 ||
            (pixels && stride < width * 4)) return false;
        MTLTextureUsage usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
        if (image_filter_) usage |= MTLTextureUsageShaderWrite;
#endif
        auto texture = NewRgbaTexture(width, height, usage);
        if (!texture) return false;
        if (pixels) {
            [texture replaceRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0
                         withBytes:pixels bytesPerRow:stride];
        } else if (!ClearTexture(texture, 0)) {
            return false;
        }
        textures_.emplace(handle, texture);
        return true;
    }

    void Release(uint64_t handle) { textures_.erase(handle); }

    bool Update(uint64_t handle, const void *pixels, uint32_t stride, const tTVPRect *rect) {
        auto texture = Texture(handle);
        if (!pixels || !IsValidRegion(texture, rect) || stride < texture.width * 4 || !Flush()) return false;
        const auto *origin = static_cast<const uint8_t *>(pixels) +
                             static_cast<size_t>(rect->top) * stride + rect->left * 4;
        [texture replaceRegion:Region(*rect) mipmapLevel:0 withBytes:origin bytesPerRow:stride];
        return true;
    }

    bool Read(uint64_t handle, void *pixels, size_t size, uint32_t stride) {
        auto texture = Texture(handle);
        if (!texture || !pixels || stride < texture.width * 4 ||
            size < static_cast<size_t>(stride) * texture.height || !Flush()) return false;
        [texture getBytes:pixels bytesPerRow:stride
              fromRegion:MTLRegionMake2D(0, 0, texture.width, texture.height) mipmapLevel:0];
        return true;
    }

    bool Clear(uint64_t handle, uint32_t rgba, const tTVPRect *rect) {
        auto texture = Texture(handle);
        if (!IsValidRegion(texture, rect) || rect->left != 0 || rect->top != 0 ||
            static_cast<NSUInteger>(rect->right) != texture.width ||
            static_cast<NSUInteger>(rect->bottom) != texture.height) return false;
        return ClearTexture(texture, rgba);
    }

    bool Copy(uint64_t destination, uint64_t source, const tTVPRect *dst, const tTVPRect *src) {
        auto target = Texture(destination);
        auto input = Texture(source);
        if (destination == source || !IsValidRegion(target, dst) || !IsValidRegion(input, src) ||
            dst->get_width() != src->get_width() || dst->get_height() != src->get_height()) return false;
        auto commands = Commands();
        auto encoder = [commands blitCommandEncoder];
        if (!encoder) return false;
        [encoder copyFromTexture:input sourceSlice:0 sourceLevel:0
                    sourceOrigin:MTLOriginMake(src->left, src->top, 0)
                      sourceSize:MTLSizeMake(src->get_width(), src->get_height(), 1)
                       toTexture:target destinationSlice:0 destinationLevel:0
               destinationOrigin:MTLOriginMake(dst->left, dst->top, 0)];
        [encoder endEncoding];
        return Submit(commands);
    }

    bool BeginBatch(uint64_t token) {
        if (batch_token_) return false;
        batch_token_ = token;
        return true;
    }

    bool EndBatch(uint64_t token) {
        if (!token || token != batch_token_) return false;
        const bool result = Flush();
        batch_token_ = 0;
        batch_failed_ = false;
        return result;
    }

    bool Flush() {
        if (batch_commands_) {
            batch_failed_ = !Complete(batch_commands_);
            batch_commands_ = nil;
        }
        return !batch_failed_;
    }

    bool Present(uint64_t handle, CVPixelBufferRef destination, aether_frame_output_plan plan) {
        return presentation_.Present(Texture(handle), destination, plan);
    }

    void ConfigureEnhancement(const GameFrameEnhancementSettings &settings) {
        presentation_.ConfigureEnhancement(settings);
    }

    bool EnhancementActive() const { return presentation_.EnhancementActive(); }

#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
    CVPixelBufferRef CopyPresentedFrame(uint64_t handle, aether_frame_output_plan plan, [[maybe_unused]] const char *runtime) {
        const auto [width, height] = plan.output;
        if (!presentation_pool_ || presentation_width_ != width || presentation_height_ != height) {
            NSDictionary *attributes = @{
                (__bridge NSString *)kCVPixelBufferWidthKey: @(width),
                (__bridge NSString *)kCVPixelBufferHeightKey: @(height),
                (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
                (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
                (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
            };
            CVPixelBufferPoolRef pool = nullptr;
            if (CVPixelBufferPoolCreate(nullptr, nullptr, (__bridge CFDictionaryRef)attributes, &pool)
                    != kCVReturnSuccess) return nullptr;
            if (presentation_pool_) CFRelease(presentation_pool_);
            presentation_pool_ = pool;
            presentation_width_ = width;
            presentation_height_ = height;
        }

        NSDictionary *limit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @3};
        CVPixelBufferRef buffer = nullptr;
        if (CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nullptr, presentation_pool_,
                (__bridge CFDictionaryRef)limit, &buffer) != kCVReturnSuccess) return nullptr;
        if (Present(handle, buffer, plan)) {
#if defined(DEBUG)
            if (!reported_presentation_) {
                NSLog(@"Aether %s published its first iOS Metal frame", runtime);
                reported_presentation_ = true;
            }
#endif
            return buffer;
        }
        CFRelease(buffer);
        return nullptr;
    }
#endif

private:
    id<MTLTexture> NewRgbaTexture(uint32_t width, uint32_t height, MTLTextureUsage usage) {
        auto *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:width height:height mipmapped:NO];
        descriptor.storageMode = MTLStorageModeShared;
        descriptor.usage = usage;
        return [device_ newTextureWithDescriptor:descriptor];
    }

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
    struct FragmentPipeline {
        id<MTLRenderPipelineState> state;
        uint32_t texture_mask;
        bool uses_parameters;
    };

    id<MTLRenderPipelineState> CompileFragmentPipeline(const std::string &source) {
        NSError *error = nil;
        auto *options = [MTLCompileOptions new];
        options.fastMathEnabled = NO;
        auto *msl = [[NSString alloc] initWithBytes:source.data() length:source.size()
                                           encoding:NSUTF8StringEncoding];
        if (!msl) return nil;
        auto library = [device_ newLibraryWithSource:msl options:options error:&error];
        auto fragment = [library newFunctionWithName:@"aether_fragment"];
        if (!fragment) return nil;
        auto *description = [MTLRenderPipelineDescriptor new];
        description.vertexFunction = fragment_vertex_;
        description.fragmentFunction = fragment;
        description.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
        return [device_ newRenderPipelineStateWithDescriptor:description error:&error];
    }

    const FragmentPipeline *FindOrCompileFragment(std::string source) {
        const auto found = fragments_.find(source);
        if (found != fragments_.end()) return &found->second;
        const auto translated = TranslateMetalProviderFragment(source);
        if (!translated) return nullptr;
        auto pipeline = CompileFragmentPipeline(translated->source);
        if (!pipeline) return nullptr;
        constexpr size_t pipeline_limit = 64;
        if (fragments_.size() == pipeline_limit) fragments_.erase(fragments_.begin());
        return &fragments_.emplace(std::move(source), FragmentPipeline{
            pipeline, translated->texture_mask, translated->uses_parameters}).first->second;
    }

    template <size_t Count>
    bool DrawFragment(const FragmentPipeline &pipeline, id<MTLTexture> target,
                      const std::array<id<MTLTexture>, Count> &inputs, const void *values, size_t size,
                      MTLLoadAction action) {
        id<MTLBuffer> uniform_buffer = nil;
        if (pipeline.uses_parameters && size > 4096) {
            uniform_buffer = [device_ newBufferWithBytes:values length:size options:MTLResourceStorageModeShared];
            if (!uniform_buffer) return false;
        }
        auto commands = Commands();
        auto *pass = ColorPass(target, action);
        if (action == MTLLoadActionClear) pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0);
        auto encoder = [commands renderCommandEncoderWithDescriptor:pass];
        if (!encoder) return false;
        [encoder setRenderPipelineState:pipeline.state];
        for (uint32_t i = 0; i < inputs.size(); ++i) {
            if ((pipeline.texture_mask & (1u << i)) == 0) continue;
            [encoder setFragmentTexture:(inputs[i] ? inputs[i] : fragment_missing_input_) atIndex:i];
            [encoder setFragmentSamplerState:fragment_sampler_ atIndex:i];
        }
        if (uniform_buffer) {
            [encoder setFragmentBuffer:uniform_buffer offset:0 atIndex:0];
        } else if (pipeline.uses_parameters) {
            [encoder setFragmentBytes:values length:size atIndex:0];
        }
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
        [encoder endEncoding];
        return Submit(commands);
    }
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
    struct ArtemisPipeline {
        FragmentPipeline renderer;
        MetalArtemisFragment layout;
    };

    const ArtemisPipeline *FindOrCompileArtemisFragment(const std::string &source) {
        const auto found = artemis_fragments_.find(source);
        if (found != artemis_fragments_.end()) return &found->second;
        auto translated = TranslateMetalArtemisFragment(source);
        if (!translated) return nullptr;
        auto pipeline = CompileFragmentPipeline(translated->program.source);
        if (!pipeline) return nullptr;
        constexpr size_t pipeline_limit = 64;
        if (artemis_fragments_.size() == pipeline_limit) artemis_fragments_.erase(artemis_fragments_.begin());
        const FragmentPipeline renderer{pipeline, translated->program.texture_mask, translated->program.uses_parameters};
        return &artemis_fragments_.emplace(source, ArtemisPipeline{renderer, std::move(*translated)}).first->second;
    }

    static const engine_runtime_shader_image_v1_t *ResolveArtemisTexture(
        const engine_runtime_fragment_shader_request_v1_t &request, const std::string &name) {
        if (name == "textureFore") return &request.foreground;
        if (name == "textureMask") return &request.mask;
        for (uint32_t index = 0; index < request.texture_count; ++index) {
            if (name == request.textures[index].name_utf8) return &request.textures[index].image;
        }
        return nullptr;
    }
#endif

    bool InitializeDevice() {
        device_ = MTLCreateSystemDefaultDevice();
        queue_ = [device_ newCommandQueue];
        return queue_ != nil;
    }

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    static std::array<uint32_t, 2> Origin(const tTVPRect &rect) {
        return {static_cast<uint32_t>(rect.left), static_cast<uint32_t>(rect.top)};
    }

    static uint32_t ClampCoordinate(double coordinate, NSUInteger limit) {
        return static_cast<uint32_t>(std::clamp(coordinate, 0.0, static_cast<double>(limit)));
    }

    bool EnsureScratch(uint32_t width, uint32_t height) {
        if (scratch_ && scratch_.width >= width && scratch_.height >= height) return true;
        auto *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:std::max<NSUInteger>(width, scratch_.width)
            height:std::max<NSUInteger>(height, scratch_.height) mipmapped:NO];
        descriptor.storageMode = MTLStorageModePrivate;
        descriptor.usage = MTLTextureUsageShaderWrite;
        auto resized = [device_ newTextureWithDescriptor:descriptor];
        if (!resized) return false;
        scratch_ = resized;
        return true;
    }
#endif

    id<MTLCommandBuffer> Commands() {
        if (!batch_token_) return [queue_ commandBuffer];
        if (batch_failed_) return nil;
        if (!batch_commands_) batch_commands_ = [queue_ commandBuffer];
        return batch_commands_;
    }

    bool Submit(id<MTLCommandBuffer> commands) {
        return batch_token_ ? commands != nil : Complete(commands);
    }

    id<MTLTexture> Texture(uint64_t handle) const {
        const auto found = textures_.find(handle);
        return found != textures_.end() ? found->second : nil;
    }

    bool ClearTexture(id<MTLTexture> texture, uint32_t rgba) {
        auto *pass = ColorPass(texture, MTLLoadActionClear);
        pass.colorAttachments[0].clearColor = MTLClearColorMake(
            (rgba & 255u) / 255.0, ((rgba >> 8) & 255u) / 255.0,
            ((rgba >> 16) & 255u) / 255.0, ((rgba >> 24) & 255u) / 255.0);
        auto commands = Commands();
        auto encoder = [commands renderCommandEncoderWithDescriptor:pass];
        if (!encoder) return false;
        [encoder endEncoding];
        return Submit(commands);
    }

    id<MTLDevice> device_;
    id<MTLCommandQueue> queue_;
    AppleFramePresenter presentation_;
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    id<MTLComputePipelineState> triangles_;
    id<MTLComputePipelineState> image_filter_;
    id<MTLTexture> scratch_;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
    id<MTLFunction> fragment_vertex_;
    id<MTLSamplerState> fragment_sampler_;
    id<MTLTexture> fragment_missing_input_;
    std::unordered_map<std::string, FragmentPipeline> fragments_;
#endif
#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
    std::unordered_map<std::string, ArtemisPipeline> artemis_fragments_;
#endif
    id<MTLCommandBuffer> batch_commands_;
    uint64_t batch_token_ = 0;
    bool batch_failed_ = false;
#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
    CVPixelBufferPoolRef presentation_pool_ = nullptr;
    uint32_t presentation_width_ = 0;
    uint32_t presentation_height_ = 0;
#if defined(DEBUG)
    bool reported_presentation_ = false;
#endif
#endif
    std::unordered_map<uint64_t, id<MTLTexture>> textures_;
};

std::mutex renderer_mutex;
std::unique_ptr<Renderer> renderer;
std::unique_ptr<Renderer> provider_renderer;
// Legacy texture objects that outlive their session cannot alias a new one.
uint64_t next_texture = 1;

template <bool Provider = false, typename Operation>
auto WithRenderer(Operation operation) -> decltype(operation(*renderer)) {
    @autoreleasepool {
        const std::lock_guard lock(renderer_mutex);
        const auto &current = Provider ? provider_renderer : renderer;
        if (current) return operation(*current);
        return {};
    }
}

template <bool Provider = false>
const TVPGodotGpuBridgeCallbacks &Callbacks() {
    static const auto callbacks = [] {
        TVPGodotGpuBridgeCallbacks table{};
        table.create_rgba = [](uint32_t width, uint32_t height, const void *pixels, uint32_t stride) {
            return WithRenderer<Provider>([&](Renderer &current) -> uint64_t {
                const auto handle = next_texture++;
                return current.Create(handle, width, height, pixels, stride) ? handle : 0;
            });
        };
        table.release_texture = [](uint64_t handle) {
            WithRenderer<Provider>([&](Renderer &current) {
                current.Release(handle);
                return true;
            });
        };
        table.update_rgba = [](uint64_t handle, const void *pixels, uint32_t stride, const tTVPRect *rect) {
            return WithRenderer<Provider>([&](Renderer &current) { return current.Update(handle, pixels, stride, rect); });
        };
        table.clear_rgba = [](uint64_t handle, uint32_t color, const tTVPRect *rect) {
            return WithRenderer<Provider>([&](Renderer &current) { return current.Clear(handle, color, rect); });
        };
        table.copy_rect = [](uint64_t dst, uint64_t src, const tTVPRect *dst_rect, const tTVPRect *src_rect) {
            return WithRenderer<Provider>([&](Renderer &current) { return current.Copy(dst, src, dst_rect, src_rect); });
        };
        table.read_rgba = [](uint64_t handle, void *pixels, size_t size, uint32_t stride) {
            return WithRenderer<Provider>([&](Renderer &current) { return current.Read(handle, pixels, size, stride); });
        };
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
        if constexpr (Provider) {
            table.copy_triangles = [](uint64_t dst, uint64_t src, uint32_t count, const tTVPRect *clip,
                                      const tTVPPointD *positions, const tTVPPointD *samples) {
                return WithRenderer<true>([&](Renderer &current) {
                    return current.DrawTriangles(dst, src, count, clip, positions, samples, 1, kMetalProviderCopyTriangles);
                });
            };
            table.draw_triangles = [](uint64_t dst, uint64_t src, uint32_t count, const tTVPRect *clip,
                                      const tTVPPointD *positions, const tTVPPointD *samples,
                                      float opacity, uint32_t mode) {
                return WithRenderer<true>([&](Renderer &current) {
                    return current.DrawTriangles(dst, src, count, clip, positions, samples, opacity, mode);
                });
            };
            table.draw_masked_triangles = [](uint64_t dst, uint64_t src, uint64_t mask, uint32_t count,
                                             const tTVPRect *clip, const tTVPPointD *positions,
                                             const tTVPPointD *samples, const tTVPPointD *mask_points,
                                             float opacity, uint32_t mode, bool inverted_mask) {
                return mask_points && WithRenderer<true>([&](Renderer &current) {
                    return current.DrawTriangles(dst, src, count, clip, positions, samples,
                                                 opacity, mode, mask, mask_points, inverted_mask);
                });
            };
            table.blend_rect2 = [](uint64_t dst, uint64_t src, uint64_t coefficients, const tTVPRect *dst_rect,
                                  const tTVPRect *src_rect, const tTVPRect *coefficients_rect,
                                  uint32_t mode, int opacity, uint32_t) {
                return WithRenderer<true>([&](Renderer &current) {
                    return current.FilterImage(dst, src, coefficients, dst_rect, src_rect, coefficients_rect,
                                               mode, opacity);
                });
            };
            table.flush = [] { return WithRenderer<true>([](Renderer &current) { return current.Flush(); }); };
        }
#endif
        if constexpr (!Provider) {
            table.flush = [] { return true; }; // Each KiriKiri write completes before returning.
        }
        return table;
    }();
    return callbacks;
}

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
const TVPGodotGpuBatchCallbacks &BatchCallbacks() {
    static const TVPGodotGpuBatchCallbacks callbacks{
        sizeof(TVPGodotGpuBatchCallbacks), TVP_GODOT_GPU_BATCH_CALLBACKS_ABI_VERSION,
        [] {
            return WithRenderer<true>([](Renderer &current) -> uint64_t {
                static uint64_t next_batch = 1;
                const auto token = next_batch++;
                return current.BeginBatch(token) ? token : 0;
            });
        },
        [](uint64_t token) {
            return WithRenderer<true>([&](Renderer &current) { return current.EndBatch(token); });
        },
    };
    return callbacks;
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
const TVPGodotGpuFilterCallbacks &FragmentCallbacks() {
    static const TVPGodotGpuFilterCallbacks callbacks{
        sizeof(TVPGodotGpuFilterCallbacks), TVP_GODOT_GPU_FILTER_CALLBACKS_ABI_VERSION,
        [](uint64_t dst, const uint64_t *sources, uint32_t source_count,
           const char *fragment_utf8, const float *constants, uint32_t constant_count) {
            return WithRenderer<true>([&](Renderer &current) {
                return current.ApplyFragment(dst, sources, source_count, fragment_utf8, constants, constant_count);
            });
        },
    };
    return callbacks;
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
bool ValidArtemisImage(const engine_runtime_shader_image_v1_t &image) {
    return image.pixels_rgba && image.width && image.height && image.width <= 16384 &&
        image.height <= 16384 && ArtemisImageStride(image) >= image.width * 4 &&
        image.pixels_size / image.height >= ArtemisImageStride(image);
}

bool ValidArtemisRequest(const engine_runtime_fragment_shader_request_v1_t *request) {
    if (!request || request->struct_size < sizeof(*request) ||
        request->api_version != ENGINE_RUNTIME_FRAGMENT_SHADER_API_VERSION ||
        !request->fragment_source_utf8 || !request->output_pixels_rgba || !ValidArtemisImage(request->foreground) ||
        request->output_pixels_size < static_cast<size_t>(request->foreground.width) * request->foreground.height * 4 ||
        (request->mask.pixels_rgba && !ValidArtemisImage(request->mask)) ||
        (request->texture_count && !request->textures) || (request->constant_count && !request->constants)) return false;
    for (uint32_t i = 0; i < request->texture_count; ++i) {
        if (!request->textures[i].name_utf8 || !ValidArtemisImage(request->textures[i].image)) return false;
    }
    for (uint32_t i = 0; i < request->constant_count; ++i) {
        if (!request->constants[i].name_utf8 ||
            (request->constants[i].value_count && !request->constants[i].values)) return false;
    }
    return true;
}
#endif

} // namespace

#if defined(AETHER_NATIVE_HOST_WITH_METAL_ARTEMIS_FRAGMENTS)
class ArtemisMetalFragments {
public:
    std::optional<engine_result_t> Apply(const engine_runtime_fragment_shader_request_v1_t &request, std::string source) {
        @autoreleasepool {
            const std::lock_guard lock(mutex_);
            if (!renderer_) {
                auto renderer = std::make_unique<Renderer>();
                if (!renderer->InitializeArtemisFragments()) return std::nullopt;
                renderer_ = std::move(renderer);
            }
            return renderer_->ApplyArtemisFragment(request, source);
        }
    }

private:
    std::mutex mutex_;
    std::unique_ptr<Renderer> renderer_;
};

static engine_result_t ExecuteArtemisMetalFragment(void *context,
                                           const engine_runtime_fragment_shader_request_v1_t *request,
                                           char *error, uint32_t error_size) {
    const auto fail = [=](engine_result_t result, const char *message) {
        if (error && error_size) strlcpy(error, message, error_size);
        return result;
    };
    if (!ValidArtemisRequest(request)) {
        return fail(ENGINE_RESULT_INVALID_ARGUMENT, "invalid Artemis shader ABI request");
    }
    constexpr size_t max_source_bytes = 256 * 1024;
    const auto size = strnlen(request->fragment_source_utf8, max_source_bytes + 1);
    if (!size || size > max_source_bytes) {
        return fail(ENGINE_RESULT_INVALID_ARGUMENT, "invalid Artemis shader source size");
    }
    try {
        auto &fragments = *static_cast<ArtemisMetalFragments *>(context);
        const auto result = fragments.Apply(*request, std::string(request->fragment_source_utf8, size));
        if (!result) return fail(ENGINE_RESULT_NOT_SUPPORTED, "Artemis Metal shader renderer is unavailable");
        if (*result == ENGINE_RESULT_NOT_SUPPORTED) {
            return fail(*result, "Metal could not compile the Artemis fragment shader");
        }
        if (*result != ENGINE_RESULT_OK) return fail(*result, "Metal could not execute the Artemis fragment shader");
        return ENGINE_RESULT_OK;
    } catch (...) {
        return fail(ENGINE_RESULT_INTERNAL_ERROR, "Metal could not execute the Artemis fragment shader");
    }
}

std::shared_ptr<ArtemisMetalFragments> NewArtemisMetalFragments() {
    try {
        return std::make_shared<ArtemisMetalFragments>();
    } catch (const std::bad_alloc &) {
        return {};
    }
}

engine_runtime_fragment_shader_host_v1_t ArtemisMetalFragmentHost(ArtemisMetalFragments &fragments) {
    return {sizeof(engine_runtime_fragment_shader_host_v1_t), ENGINE_RUNTIME_FRAGMENT_SHADER_API_VERSION,
        &fragments, &ExecuteArtemisMetalFragment};
}
#endif

#if defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_METAL)
bool BeginKirikiriMetalPresentation(engine_handle_t engine) {
    auto current = std::make_unique<Renderer>();
    if (!current->Initialize()) return false;
    engine_option_t option{};
    option.key_utf8 = "renderer";
    option.value_utf8 = "GpuBridge";
    if (engine_set_option(engine, &option) != ENGINE_RESULT_OK) return false;
    {
        const std::lock_guard lock(renderer_mutex);
        renderer = std::move(current);
    }
    engine_register_godot_gpu_bridge(&Callbacks());
    return true;
}

void EndKirikiriMetalPresentation() {
    engine_register_godot_gpu_bridge(nullptr);
    const std::lock_guard lock(renderer_mutex);
    renderer.reset();
}

void SetKirikiriMetalFrameEnhancement(const GameFrameEnhancementSettings &settings) {
    WithRenderer([&](Renderer &current) {
        current.ConfigureEnhancement(settings);
        return true;
    });
}

bool KirikiriMetalFrameEnhancementActive() {
    return WithRenderer([](Renderer &current) { return current.EnhancementActive(); });
}

uint64_t KirikiriMetalFrameTexture(engine_handle_t engine, const engine_frame_desc_t &frame) {
    uint64_t handle = 0;
    uint64_t serial = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    if (engine_get_godot_native_frame_texture(engine, &handle, &width, &height, &serial) != ENGINE_RESULT_OK ||
        serial != frame.frame_serial || width != frame.width || height != frame.height) return 0;
    return handle;
}

bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination) {
    return PresentKirikiriMetalFrame(texture, destination, false);
}

bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination, bool nearest) {
    if (!destination) return false;
    const aether_frame_output_size size{static_cast<uint32_t>(CVPixelBufferGetWidth(destination)),
                                        static_cast<uint32_t>(CVPixelBufferGetHeight(destination))};
    return PresentKirikiriMetalFrame(texture, destination, {size, size, nearest ? AETHER_FRAME_OUTPUT_NEAREST : 0u});
}

bool PresentKirikiriMetalFrame(uint64_t texture, CVPixelBufferRef destination, aether_frame_output_plan plan) {
    return WithRenderer([&](Renderer &current) { return current.Present(texture, destination, plan); });
}

bool ReadKirikiriMetalFrame(uint64_t texture, void *pixels, size_t size, uint32_t stride) {
    return WithRenderer([&](Renderer &current) { return current.Read(texture, pixels, size, stride); });
}

#if defined(AETHER_NATIVE_HOST_WITH_IOS_KIRIKIRI_METAL)
CVPixelBufferRef CopyKirikiriMetalFrame(uint64_t texture, uint32_t width, uint32_t height) {
    return CopyKirikiriMetalFrame(texture, width, height, false);
}

CVPixelBufferRef CopyKirikiriMetalFrame(uint64_t texture, uint32_t width, uint32_t height, bool nearest) {
    const aether_frame_output_size size{width, height};
    return CopyKirikiriMetalFrame(texture, {size, size, nearest ? AETHER_FRAME_OUTPUT_NEAREST : 0u});
}

CVPixelBufferRef CopyKirikiriMetalFrame(uint64_t texture, aether_frame_output_plan plan) {
    return WithRenderer([&](Renderer &current) { return current.CopyPresentedFrame(texture, plan, "KiriKiri"); });
}
#endif
#endif

#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
bool BeginMetalProviderGpu(MetalProviderGpuCallbacks &callbacks) {
    @autoreleasepool {
        const std::lock_guard lock(renderer_mutex);
        if (provider_renderer) return false;
        auto current = std::make_unique<Renderer>();
        if (!current->InitializeProvider()) return false;
        provider_renderer = std::move(current);
        callbacks = {&Callbacks<true>(), &BatchCallbacks()};
#if defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_FRAGMENTS)
        callbacks.fragments = &FragmentCallbacks();
#endif
        return true;
    }
}

void EndMetalProviderGpu() {
    @autoreleasepool {
        const std::lock_guard lock(renderer_mutex);
        provider_renderer.reset();
    }
}
#endif
} // namespace aether::native_host
#endif

#if !defined(AETHER_NATIVE_HOST_WITH_KIRIKIRI_METAL)
namespace aether::native_host {

bool BeginKirikiriMetalPresentation(engine_handle_t) { return false; }
void EndKirikiriMetalPresentation() {}
void SetKirikiriMetalFrameEnhancement(const GameFrameEnhancementSettings &) {}
bool KirikiriMetalFrameEnhancementActive() { return false; }
uint64_t KirikiriMetalFrameTexture(engine_handle_t, const engine_frame_desc_t &) { return 0; }
bool PresentKirikiriMetalFrame(uint64_t, CVPixelBufferRef) { return false; }
bool PresentKirikiriMetalFrame(uint64_t, CVPixelBufferRef, bool) { return false; }
bool PresentKirikiriMetalFrame(uint64_t, CVPixelBufferRef, aether_frame_output_plan) { return false; }
bool ReadKirikiriMetalFrame(uint64_t, void *, size_t, uint32_t) { return false; }

} // namespace aether::native_host
#endif

#if !defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
namespace aether::native_host {

bool BeginMetalProviderGpu(MetalProviderGpuCallbacks &) { return false; }
void EndMetalProviderGpu() {}

} // namespace aether::native_host
#endif

namespace aether::native_host {

bool BeginArtemisMetalGpu() {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    MetalProviderGpuCallbacks callbacks;
    if (!BeginMetalProviderGpu(callbacks)) return false;
    if (!WithRenderer<true>([](Renderer &current) { return current.InitializePresentation(); })) {
        EndMetalProviderGpu();
        return false;
    }
    engine_register_godot_gpu_bridge(callbacks.textures);
    engine_register_godot_gpu_batch_bridge(callbacks.batches);
    return true;
#else
    return false;
#endif
}

void EndArtemisMetalGpu() {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    engine_register_godot_gpu_batch_bridge(nullptr);
    engine_register_godot_gpu_bridge(nullptr);
    EndMetalProviderGpu();
#endif
}

uint64_t ArtemisMetalFrameTexture(engine_handle_t engine, const engine_frame_desc_t &frame) {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    uint64_t handle = 0;
    uint64_t serial = 0;
    uint32_t width = 0;
    uint32_t height = 0;
    if (engine_get_godot_native_frame_texture(engine, &handle, &width, &height, &serial) == ENGINE_RESULT_OK &&
        serial == frame.frame_serial && width == frame.width && height == frame.height) return handle;
#else
    (void)engine;
    (void)frame;
#endif
    return 0;
}

bool PresentArtemisMetalFrame(uint64_t texture, CVPixelBufferRef destination, aether_frame_output_plan plan) {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    return WithRenderer<true>([&](Renderer &current) {
        return current.Flush() && current.Present(texture, destination, plan);
    });
#else
    (void)texture;
    (void)destination;
    (void)plan;
    return false;
#endif
}

void SetArtemisMetalFrameEnhancement(const GameFrameEnhancementSettings &settings) {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    WithRenderer<true>([&](Renderer &current) {
        current.ConfigureEnhancement(settings);
        return true;
    });
#else
    (void)settings;
#endif
}

bool ArtemisMetalFrameEnhancementActive() {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    return WithRenderer<true>([](Renderer &current) { return current.EnhancementActive(); });
#else
    return false;
#endif
}

#if defined(AETHER_NATIVE_HOST_FLUTTER_IOS)
CVPixelBufferRef CopyArtemisMetalFrame(uint64_t texture, aether_frame_output_plan plan) {
#if defined(AETHER_NATIVE_HOST_WITH_ARTEMIS) && defined(AETHER_NATIVE_HOST_WITH_METAL_PROVIDER_GPU)
    return WithRenderer<true>([&](Renderer &current) {
        return current.Flush() ? current.CopyPresentedFrame(texture, plan, "Artemis") : nullptr;
    });
#else
    (void)texture;
    (void)plan;
    return nullptr;
#endif
}
#endif

} // namespace aether::native_host
