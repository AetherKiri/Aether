#include "mages_metal_gpu.h"
#include "host_shaders.h"

#import <Metal/Metal.h>

#include <algorithm>
#include <cstdio>
#include <cstring>
#include <exception>
#include <map>
#include <mutex>
#include <string_view>
#include <tuple>
#include <unordered_map>
#include <utility>

namespace aetherkiri::mages {
namespace {

struct ShaderStage {
    std::string_view source;
    const char *entry;
    uint32_t texture_mask;
    uint32_t uniform_bytes;
    uint32_t vertex_stride;
};

#include "metal_shaders.inc"

template <size_t Size>
auto IndexShaders(const ShaderStage (&shaders)[Size]) {
    std::unordered_map<std::string_view, const ShaderStage *> index;
    for (const auto &shader : shaders) index.emplace(shader.source, &shader);
    return index;
}

constexpr size_t kRgbaBytes = 4;
constexpr size_t kBlitAlignment = 256;
constexpr uint32_t kMaxTextureDimension = 16384;
constexpr MTLPixelFormat kColorFormat = MTLPixelFormatRGBA8Unorm;
constexpr MTLPixelFormat kDepthFormat = MTLPixelFormatDepth32Float;

size_t BlitStride(uint32_t width) {
    return (width * kRgbaBytes + kBlitAlignment - 1) & ~(kBlitAlignment - 1);
}

struct Texture {
    id<MTLTexture> color;
    id<MTLTexture> depth;
};

class Renderer {
public:
    Renderer() {
        device_ = MTLCreateSystemDefaultDevice();
        queue_ = [device_ newCommandQueue];
        dispatch_data_t bytes = dispatch_data_create(kMetalLibrary, sizeof(kMetalLibrary),
            nullptr, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
        NSError *error = nil;
        library_ = [device_ newLibraryWithData:bytes error:&error];
        if (!library_ && error) {
            std::fprintf(stderr, "[mages-metal] %s\n", error.localizedDescription.UTF8String);
        }

        MTLSamplerDescriptor *sampler = [[MTLSamplerDescriptor alloc] init];
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        clamp_ = [device_ newSamplerStateWithDescriptor:sampler];
        sampler.sAddressMode = sampler.tAddressMode = MTLSamplerAddressModeRepeat;
        repeat_ = [device_ newSamplerStateWithDescriptor:sampler];

        MTLDepthStencilDescriptor *depth = [[MTLDepthStencilDescriptor alloc] init];
        depth.depthCompareFunction = MTLCompareFunctionLess;
        depth_read_ = [device_ newDepthStencilStateWithDescriptor:depth];
        depth.depthWriteEnabled = YES;
        depth_write_ = [device_ newDepthStencilStateWithDescriptor:depth];
    }

    bool Ready() const { return queue_ && library_ && clamp_ && repeat_ && depth_read_ && depth_write_; }

    uint64_t Create(uint32_t width, uint32_t height, const void *pixels, uint32_t stride) {
        if (!width || !height || width > kMaxTextureDimension || height > kMaxTextureDimension ||
            (pixels && stride < width * kRgbaBytes)) return 0;
        id<MTLTexture> color = NewTexture(kColorFormat, width, height,
            MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead);
        if (!color || !(pixels ? Upload(color, pixels, stride) : Clear(color, 0))) return 0;
        const uint64_t handle = ++next_texture_;
        textures_.emplace(handle, Texture{color, nil});
        return handle;
    }

    void Release(uint64_t handle) { textures_.erase(handle); }

    bool Update(uint64_t handle, const void *pixels, uint32_t stride) {
        auto texture = textures_.find(handle);
        return texture != textures_.end() && Upload(texture->second.color, pixels, stride);
    }

    bool Clear(uint64_t handle, uint32_t rgba) {
        auto texture = textures_.find(handle);
        return texture != textures_.end() && Clear(texture->second.color, rgba);
    }

    bool Copy(uint64_t target, uint64_t source, uint32_t width, uint32_t height) {
        auto dst = textures_.find(target);
        auto src = textures_.find(source);
        if (dst == textures_.end() || src == textures_.end()) return false;
        id<MTLTexture> to = dst->second.color;
        id<MTLTexture> from = src->second.color;
        if (!width || !height || width > from.width || width > to.width ||
            height > from.height || height > to.height) return false;
        if (from == to) return true;
        id<MTLCommandBuffer> commands = Commands();
        return Blit(commands, to, from, width, height) && Submit(commands);
    }

    bool Read(uint64_t handle, void *pixels, size_t size, uint32_t stride) {
        const auto found = textures_.find(handle);
        if (found == textures_.end() || !pixels) return false;
        id<MTLTexture> from = found->second.color;
        const auto row_bytes = from.width * kRgbaBytes;
        if (stride < row_bytes || size < stride * (from.height - 1) + row_bytes) return false;

        const auto pitch = BlitStride(static_cast<uint32_t>(from.width));
        id<MTLBuffer> staging = [device_ newBufferWithLength:pitch * from.height
                                                  options:MTLResourceStorageModeShared];
        if (!staging) return false;
        id<MTLCommandBuffer> commands = Commands();
        id<MTLBlitCommandEncoder> encoder = [commands blitCommandEncoder];
        if (!encoder) return false;
        [encoder copyFromTexture:from sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
             sourceSize:MTLSizeMake(from.width, from.height, 1) toBuffer:staging
             destinationOffset:0 destinationBytesPerRow:pitch destinationBytesPerImage:pitch * from.height];
        [encoder endEncoding];
        // Reading a texture from the engine can happen in the middle of its
        // command batch. Submit that prefix now, then resume batching.
        if (!(batch_token_ ? FlushBatch() : Complete(commands))) return false;

        const auto *source = static_cast<const uint8_t *>(staging.contents);
        auto *target = static_cast<uint8_t *>(pixels);
        for (NSUInteger y = 0; y < from.height; ++y) {
            std::memcpy(target + y * stride, source + y * pitch, row_bytes);
        }
        return true;
    }

    bool Draw(const impacto_host_gpu_draw_t *request) {
        if (!request || request->struct_size < sizeof(*request) ||
            !request->vertex_source || !request->fragment_source || !request->vertices ||
            !request->uniforms || !request->vertex_count || request->vertex_count % 3 ||
            request->blend > 4 || request->cull > 2) return false;

        static const auto vertices = IndexShaders(kVertexShaders);
        static const auto fragments = IndexShaders(kFragmentShaders);
        const auto vertex = vertices.find(request->vertex_source);
        const auto fragment = fragments.find(request->fragment_source);
        if (vertex == vertices.end() || fragment == fragments.end()) {
            std::fputs("[mages-metal] unsupported Impacto shader source\n", stderr);
            return false;
        }
        const auto &vs = *vertex->second;
        const auto &fs = *fragment->second;
        const size_t vertex_bytes = size_t{request->vertex_float_count} * sizeof(float);
        const auto uniform_bytes = std::max(vs.uniform_bytes, fs.uniform_bytes);
        if (size_t{request->vertex_count} * vs.vertex_stride != request->vertex_float_count ||
            request->uniform_bytes < uniform_bytes || vertex_bytes > device_.maxBufferLength) return false;

        auto target = textures_.find(request->target);
        if (target == textures_.end()) return false;
        id<MTLTexture> color = target->second.color;
        const int width = static_cast<int>(color.width);
        const int height = static_cast<int>(color.height);
        const int left = std::clamp(request->clip[0], 0, width);
        const int top = std::clamp(request->clip[1], 0, height);
        const int right = std::clamp(request->clip[2], 0, width);
        const int bottom = std::clamp(request->clip[3], 0, height);
        if (right <= left || bottom <= top) return true;

        const bool with_depth = request->depth_test != 0;
        id<MTLRenderPipelineState> pipeline = Pipeline(vs, fs, request->blend, with_depth);
        id<MTLBuffer> vertex_data = [device_ newBufferWithBytes:request->vertices length:vertex_bytes
                                                       options:MTLResourceStorageModeShared];
        id<MTLBuffer> params = [device_ newBufferWithBytes:request->uniforms length:uniform_bytes
                                                  options:MTLResourceStorageModeShared];
        if (!pipeline || !vertex_data || !params) return false;

        id<MTLTexture> inputs[4]{};
        for (uint32_t index = 0; index < 4; ++index) {
            if (!((vs.texture_mask | fs.texture_mask) & (1u << index))) continue;
            const auto input = textures_.find(request->textures[index]);
            if (input == textures_.end()) return false;
            inputs[index] = input->second.color;
        }

        id<MTLCommandBuffer> commands = Commands();
        id<MTLTexture> snapshot = nil;
        for (auto &input : inputs) {
            if (input != color) continue;
            if (!snapshot) {
                snapshot = NewTexture(kColorFormat, color.width, color.height, MTLTextureUsageShaderRead);
                if (!snapshot || !Blit(commands, snapshot, color, color.width, color.height)) return false;
            }
            input = snapshot;
        }

        MTLRenderPassDescriptor *pass = ColorPass(color, MTLLoadActionLoad);
        if (with_depth) {
            const bool new_depth = !target->second.depth;
            if (new_depth) {
                target->second.depth = NewTexture(kDepthFormat, color.width, color.height,
                    MTLTextureUsageRenderTarget);
            }
            if (!target->second.depth) return false;
            pass.depthAttachment.texture = target->second.depth;
            pass.depthAttachment.loadAction = new_depth || request->clear_depth ? MTLLoadActionClear : MTLLoadActionLoad;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            pass.depthAttachment.clearDepth = 1;
        }

        id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
        if (!encoder) return false;
        [encoder setRenderPipelineState:pipeline];
        [encoder setScissorRect:MTLScissorRect{NSUInteger(left), NSUInteger(top),
                                               NSUInteger(right - left), NSUInteger(bottom - top)}];
        [encoder setFrontFacingWinding:MTLWindingCounterClockwise];
        [encoder setCullMode:request->cull == 1 ? MTLCullModeBack :
                             request->cull == 2 ? MTLCullModeFront : MTLCullModeNone];
        if (with_depth) [encoder setDepthStencilState:request->depth_write ? depth_write_ : depth_read_];
        [encoder setVertexBuffer:vertex_data offset:0 atIndex:0];
        [encoder setVertexBuffer:params offset:0 atIndex:1];
        [encoder setFragmentBuffer:params offset:0 atIndex:1];
        id<MTLSamplerState> sampler = request->repeat ? repeat_ : clamp_;
        for (uint32_t index = 0; index < 4; ++index) {
            if (vs.texture_mask & (1u << index)) {
                [encoder setVertexTexture:inputs[index] atIndex:index + 2];
                [encoder setVertexSamplerState:sampler atIndex:index + 2];
            }
            if (fs.texture_mask & (1u << index)) {
                [encoder setFragmentTexture:inputs[index] atIndex:index + 2];
                [encoder setFragmentSamplerState:sampler atIndex:index + 2];
            }
        }
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:request->vertex_count];
        [encoder endEncoding];
        return Submit(commands);
    }

    uint64_t BeginBatch() {
        if (batch_token_) return 0;
        batch_token_ = ++next_batch_;
        return batch_token_;
    }

    bool EndBatch(uint64_t token) {
        if (!token || token != batch_token_) return false;
        batch_token_ = 0;
        return FlushBatch();
    }

    std::mutex mutex;

private:
    id<MTLTexture> NewTexture(MTLPixelFormat format, NSUInteger width, NSUInteger height,
                              MTLTextureUsage usage) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
            width:width height:height mipmapped:NO];
        desc.storageMode = MTLStorageModePrivate;
        desc.usage = usage;
        return [device_ newTextureWithDescriptor:desc];
    }

    static MTLRenderPassDescriptor *ColorPass(id<MTLTexture> texture, MTLLoadAction load) {
        MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = texture;
        pass.colorAttachments[0].loadAction = load;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        return pass;
    }

    bool Clear(id<MTLTexture> target, uint32_t rgba) {
        auto channel = [rgba](unsigned shift) { return double((rgba >> shift) & 0xffu) / 255.; };
        MTLRenderPassDescriptor *pass = ColorPass(target, MTLLoadActionClear);
        pass.colorAttachments[0].clearColor = MTLClearColorMake(channel(24), channel(16), channel(8), channel(0));
        id<MTLCommandBuffer> commands = Commands();
        id<MTLRenderCommandEncoder> encoder = [commands renderCommandEncoderWithDescriptor:pass];
        if (!encoder) return false;
        [encoder endEncoding];
        return Submit(commands);
    }

    bool Upload(id<MTLTexture> target, const void *pixels, uint32_t stride) {
        const size_t row_bytes = target.width * kRgbaBytes;
        if (!pixels || stride < row_bytes) return false;
        const auto pitch = BlitStride(static_cast<uint32_t>(target.width));
        id<MTLBuffer> staging = [device_ newBufferWithLength:pitch * target.height
                                                  options:MTLResourceStorageModeShared];
        if (!staging) return false;

        auto *destination = static_cast<uint8_t *>(staging.contents);
        const auto *source = static_cast<const uint8_t *>(pixels);
        for (NSUInteger y = 0; y < target.height; ++y) {
            std::memcpy(destination + y * pitch, source + y * stride, row_bytes);
        }

        id<MTLCommandBuffer> commands = Commands();
        id<MTLBlitCommandEncoder> encoder = [commands blitCommandEncoder];
        if (!encoder) return false;
        [encoder copyFromBuffer:staging sourceOffset:0 sourceBytesPerRow:pitch
             sourceBytesPerImage:pitch * target.height sourceSize:MTLSizeMake(target.width, target.height, 1)
             toTexture:target destinationSlice:0 destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
        [encoder endEncoding];
        return Submit(commands);
    }

    static bool Blit(id<MTLCommandBuffer> commands, id<MTLTexture> dst, id<MTLTexture> src,
                     NSUInteger width, NSUInteger height) {
        id<MTLBlitCommandEncoder> encoder = [commands blitCommandEncoder];
        if (!encoder) return false;
        const auto origin = MTLOriginMake(0, 0, 0);
        [encoder copyFromTexture:src sourceSlice:0 sourceLevel:0 sourceOrigin:origin
             sourceSize:MTLSizeMake(width, height, 1) toTexture:dst destinationSlice:0
             destinationLevel:0 destinationOrigin:origin];
        [encoder endEncoding];
        return true;
    }

    id<MTLRenderPipelineState> Pipeline(const ShaderStage &vertex, const ShaderStage &fragment,
                                        uint32_t blend, bool depth) {
        const PipelineKey key{vertex.entry, fragment.entry, blend, depth};
        const auto found = pipelines_.find(key);
        if (found != pipelines_.end()) return found->second;

        MTLRenderPipelineDescriptor *desc = [[MTLRenderPipelineDescriptor alloc] init];
        desc.vertexFunction = [library_ newFunctionWithName:[NSString stringWithUTF8String:vertex.entry]];
        desc.fragmentFunction = [library_ newFunctionWithName:[NSString stringWithUTF8String:fragment.entry]];
        if (!desc.vertexFunction || !desc.fragmentFunction) return nil;
        desc.depthAttachmentPixelFormat = depth ? kDepthFormat : MTLPixelFormatInvalid;
        MTLRenderPipelineColorAttachmentDescriptor *color = desc.colorAttachments[0];
        color.pixelFormat = kColorFormat;
        color.blendingEnabled = blend != 3;
        color.sourceRGBBlendFactor = blend == 2 ? MTLBlendFactorOne : MTLBlendFactorSourceAlpha;
        color.destinationRGBBlendFactor = blend == 1 ? MTLBlendFactorOne : MTLBlendFactorOneMinusSourceAlpha;
        color.sourceAlphaBlendFactor = MTLBlendFactorOne;
        color.destinationAlphaBlendFactor = blend == 2 || blend == 4
            ? MTLBlendFactorOneMinusSourceAlpha : MTLBlendFactorOne;
        NSError *error = nil;
        id<MTLRenderPipelineState> pipeline = [device_ newRenderPipelineStateWithDescriptor:desc error:&error];
        if (pipeline) {
            pipelines_.emplace(key, pipeline);
        } else if (error) {
            std::fprintf(stderr, "[mages-metal] %s\n", error.localizedDescription.UTF8String);
        }
        return pipeline;
    }

    id<MTLCommandBuffer> Commands() {
        if (!batch_token_) return [queue_ commandBuffer];
        if (!batch_commands_) batch_commands_ = [queue_ commandBuffer];
        return batch_commands_;
    }

    bool Submit(id<MTLCommandBuffer> commands) {
        return commands && (batch_token_ || Complete(commands));
    }

    bool FlushBatch() {
        id<MTLCommandBuffer> pending = batch_commands_;
        batch_commands_ = nil;
        return !pending || Complete(pending);
    }

    static bool Complete(id<MTLCommandBuffer> commands) {
        [commands commit];
        [commands waitUntilCompleted];
        if (commands.status == MTLCommandBufferStatusCompleted) return true;
        if (commands.error) {
            std::fprintf(stderr, "[mages-metal] %s\n", commands.error.localizedDescription.UTF8String);
        }
        return false;
    }

    id<MTLDevice> device_;
    id<MTLCommandQueue> queue_;
    id<MTLLibrary> library_;
    id<MTLSamplerState> clamp_;
    id<MTLSamplerState> repeat_;
    id<MTLDepthStencilState> depth_read_;
    id<MTLDepthStencilState> depth_write_;
    uint64_t next_texture_ = 0;
    uint64_t next_batch_ = 0;
    uint64_t batch_token_ = 0;
    id<MTLCommandBuffer> batch_commands_;
    std::unordered_map<uint64_t, Texture> textures_;
    using PipelineKey = std::tuple<std::string_view, std::string_view, uint32_t, bool>;
    std::map<PipelineKey, id<MTLRenderPipelineState>> pipelines_;
};

Renderer &SharedRenderer() {
    static Renderer renderer;
    return renderer;
}

template <typename Call>
auto WithRenderer(Call call) -> decltype(call(std::declval<Renderer &>())) {
    @autoreleasepool {
        try {
            auto &renderer = SharedRenderer();
            if (!renderer.Ready()) return {};
            std::lock_guard<std::mutex> lock(renderer.mutex);
            return call(renderer);
        } catch (const std::exception &error) {
            std::fprintf(stderr, "[mages-metal] %s\n", error.what());
            return {};
        }
    }
}

}  // namespace

const impacto_host_gpu_callbacks_t *MetalGpuCallbacks() {
    static const impacto_host_gpu_callbacks_t callbacks{
        sizeof(impacto_host_gpu_callbacks_t),
        IMPACTO_HOST_GPU_API_VERSION,
        [](uint32_t w, uint32_t h, const void *p, uint32_t stride) {
            return WithRenderer([&](Renderer &r) { return r.Create(w, h, p, stride); });
        },
        [](uint64_t id) {
            WithRenderer([&](Renderer &r) { r.Release(id); return true; });
        },
        [](uint64_t id, const void *p, uint32_t stride) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Update(id, p, stride); });
        },
        [](uint64_t id, uint32_t rgba) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Clear(id, rgba); });
        },
        [](uint64_t dst, uint64_t src, uint32_t w, uint32_t h) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Copy(dst, src, w, h); });
        },
        [](uint64_t id, void *p, size_t size, uint32_t stride) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Read(id, p, size, stride); });
        },
        [](const impacto_host_gpu_draw_t *request) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.Draw(request); });
        },
        [] { return WithRenderer([](Renderer &r) { return r.BeginBatch(); }); },
        [](uint64_t token) -> int32_t {
            return WithRenderer([&](Renderer &r) { return r.EndBatch(token); });
        },
        nullptr,  // Metal allocations are available on the engine thread.
    };
    return WithRenderer([](Renderer &) { return &callbacks; });
}

}  // namespace aetherkiri::mages
