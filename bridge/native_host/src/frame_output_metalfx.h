#pragma once

#import <Metal/Metal.h>

#if __has_include(<MetalFX/MTLFXSpatialScaler.h>)
#include <array>
@protocol MTLFXSpatialScaler;
#endif

namespace aether::native_host {

class FrameOutputMetalFX {
public:
    FrameOutputMetalFX() = default;
    FrameOutputMetalFX(const FrameOutputMetalFX &) = delete;
    FrameOutputMetalFX &operator=(const FrameOutputMetalFX &) = delete;

    // Callers can cache this device check before uploading a CPU frame.
    static bool IsAvailable(id<MTLDevice> device);

    // Encode perceptual SDR upscaling into the caller's command buffer. Reuse
    // this instance serially. MetalFX produces opaque final output.
    // False leaves the target available for the caller's Bicubic fallback.
    bool Encode(id<MTLCommandBuffer> command, id<MTLTexture> source, id<MTLTexture> target);

    // Stop retrying a configuration after the command buffer reports failure.
    void DisableCurrentConfiguration();

private:
#if __has_include(<MetalFX/MTLFXSpatialScaler.h>)
    id<MTLDevice> device_ = nil;
    id<MTLCommandQueue> queue_ = nil;
    bool supported_ = false;
    std::array<NSUInteger, 6> configuration_{};
    id<MTLFXSpatialScaler> scaler_ = nil;
    id<MTLTexture> input_scratch_ = nil;
    id<MTLTexture> output_scratch_ = nil;
#endif
};

} // namespace aether::native_host
