#include "frame_output_metalfx.h"

#if __has_include(<MetalFX/MTLFXSpatialScaler.h>)
#import <MetalFX/MTLFXSpatialScaler.h>

namespace aether::native_host {
namespace {

constexpr NSUInteger maximum_size = 4096;

bool CanUseTexture(id<MTLTexture> texture) {
    return texture.textureType == MTLTextureType2D && texture.sampleCount == 1 &&
        !texture.framebufferOnly && texture.storageMode != MTLStorageModeMemoryless &&
        texture.hazardTrackingMode != MTLHazardTrackingModeUntracked &&
        (texture.pixelFormat == MTLPixelFormatRGBA8Unorm ||
         texture.pixelFormat == MTLPixelFormatBGRA8Unorm);
}

bool HasUsage(id<MTLTexture> texture, MTLTextureUsage usage) {
    return (texture.usage & usage) == usage;
}

id<MTLTexture> NewScratch(id<MTLDevice> device, id<MTLTexture> model, MTLTextureUsage usage) {
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:model.pixelFormat
        width:model.width height:model.height mipmapped:NO];
    descriptor.storageMode = MTLStorageModePrivate;
    descriptor.usage = usage;
    return [device newTextureWithDescriptor:descriptor];
}

bool CopyTexture(id<MTLCommandBuffer> command, id<MTLTexture> source, id<MTLTexture> target) {
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    if (!blit) return false;
    const auto origin = MTLOriginMake(0, 0, 0);
    [blit copyFromTexture:source sourceSlice:0 sourceLevel:0 sourceOrigin:origin
        sourceSize:MTLSizeMake(source.width, source.height, 1)
        toTexture:target destinationSlice:0 destinationLevel:0 destinationOrigin:origin];
    [blit endEncoding];
    return true;
}

} // namespace

bool FrameOutputMetalFX::IsAvailable(id<MTLDevice> device) {
    if (@available(macOS 13.0, iOS 16.0, *)) {
        return device && [MTLFXSpatialScalerDescriptor supportsDevice:device];
    }
    return false;
}

void FrameOutputMetalFX::DisableCurrentConfiguration() {
    scaler_ = nil;
    input_scratch_ = nil;
    output_scratch_ = nil;
}

bool FrameOutputMetalFX::Encode(id<MTLCommandBuffer> command, id<MTLTexture> source, id<MTLTexture> target) {
    if (@available(macOS 13.0, iOS 16.0, *)) {
        id<MTLDevice> device = command.device;
        if (!device || !command.retainedReferences || command.status >= MTLCommandBufferStatusCommitted ||
            source.device != device || target.device != device ||
            !CanUseTexture(source) || !CanUseTexture(target) ||
            !source.width || !source.height ||
            source.width > target.width || source.height > target.height ||
            (source.width == target.width && source.height == target.height) ||
            target.width > maximum_size || target.height > maximum_size) return false;

        if (device_ != device) {
            device_ = device;
            supported_ = IsAvailable(device);
            queue_ = nil;
            DisableCurrentConfiguration();
        }
        if (!supported_) return false;

        const std::array<NSUInteger, 6> configuration{
            source.width, source.height, source.pixelFormat,
            target.width, target.height, target.pixelFormat,
        };
        if (queue_ != command.commandQueue || configuration_ != configuration) {
            queue_ = command.commandQueue;
            configuration_ = configuration;
            input_scratch_ = nil;
            output_scratch_ = nil;

            MTLFXSpatialScalerDescriptor *descriptor = [MTLFXSpatialScalerDescriptor new];
            descriptor.inputWidth = source.width;
            descriptor.inputHeight = source.height;
            descriptor.colorTextureFormat = source.pixelFormat;
            descriptor.outputWidth = target.width;
            descriptor.outputHeight = target.height;
            descriptor.outputTextureFormat = target.pixelFormat;
            descriptor.colorProcessingMode = MTLFXSpatialScalerColorProcessingModePerceptual;
            scaler_ = [descriptor newSpatialScalerWithDevice:device];
        }
        if (!scaler_) return false;

        id<MTLTexture> input = source;
        if (!HasUsage(source, scaler_.colorTextureUsage)) {
            if (!input_scratch_) input_scratch_ = NewScratch(device, source, scaler_.colorTextureUsage);
            input = input_scratch_;
        }
        id<MTLTexture> output = target;
        // MetalFX can retain its last output internally. Keep external
        // IOSurfaces in the blit only so their producer's pool can recycle them.
        if (target.iosurface || target.storageMode != MTLStorageModePrivate ||
            !HasUsage(target, scaler_.outputTextureUsage)) {
            if (!output_scratch_) output_scratch_ = NewScratch(device, target, scaler_.outputTextureUsage);
            output = output_scratch_;
        }
        if (!input || !output || (input != source && !CopyTexture(command, source, input))) return false;

        scaler_.inputContentWidth = source.width;
        scaler_.inputContentHeight = source.height;
        scaler_.colorTexture = input;
        scaler_.outputTexture = output;
        [scaler_ encodeToCommandBuffer:command];
        scaler_.colorTexture = nil;
        scaler_.outputTexture = nil;
        return output == target || CopyTexture(command, output, target);
    }
    return false;
}

} // namespace aether::native_host

#else

namespace aether::native_host {

bool FrameOutputMetalFX::IsAvailable(id<MTLDevice>) {
    return false;
}

void FrameOutputMetalFX::DisableCurrentConfiguration() {}

bool FrameOutputMetalFX::Encode(id<MTLCommandBuffer>, id<MTLTexture>, id<MTLTexture>) {
    return false;
}

} // namespace aether::native_host

#endif
