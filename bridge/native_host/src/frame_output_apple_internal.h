#pragma once

#include "aether/native_host/frame_output_apple.h"
#include "frame_enhancement_metal.h"
#include "frame_output_metalfx.h"

namespace aether::native_host {

class AppleFramePresenter {
public:
    ~AppleFramePresenter();
    bool Initialize(id<MTLCommandQueue> queue);
    bool Present(id<MTLTexture> source, CVPixelBufferRef target, aether_frame_output_plan plan);
    bool PresentRgba(const aether_frame_output_source &source, CVPixelBufferRef target,
                     aether_frame_output_plan plan);
    void ConfigureEnhancement(const GameFrameEnhancementSettings &settings);
    bool HasEnhancement() const;
    bool EnhancementActive() const { return enhancement_active_; }
    id<MTLDevice> Device() const { return queue_.device; }

private:
    bool PresentTexture(id<MTLTexture> source, CVPixelBufferRef target, aether_frame_output_plan plan,
                        bool allow_unenhanced);
    bool Render(id<MTLTexture> source, id<MTLTexture> target, aether_frame_output_plan plan,
                bool spatial, bool enhance);
    bool EncodeSampling(id<MTLCommandBuffer> commands, id<MTLTexture> source,
                        id<MTLTexture> target, uint32_t sampling);

    id<MTLCommandQueue> queue_ = nil;
    id<MTLRenderPipelineState> pipeline_ = nil;
    CVMetalTextureCacheRef cache_ = nullptr;
    id<MTLTexture> intermediate_ = nil;
    id<MTLTexture> upload_ = nil;
    FrameOutputMetalFX spatial_;
    AppleFrameEnhancer enhancement_;
    bool enhancement_active_ = false;
    bool spatial_available_ = false;
};

} // namespace aether::native_host
