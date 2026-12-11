#pragma once

#include "aether/native_host/frame_output.h"
#include "game_frame_enhancement_settings.h"

#import <Metal/Metal.h>

#include <memory>

namespace aether::native_host {

class AppleFrameEnhancer {
public:
    AppleFrameEnhancer();
    ~AppleFrameEnhancer();

    void Configure(GameFrameEnhancementSettings settings);
    bool IsEnabled() const;
    id<MTLTexture> Encode(id<MTLCommandBuffer> commands, id<MTLTexture> source,
                         aether_frame_output_size target);
    void Disable();

private:
    struct Effect;
    std::unique_ptr<Effect> effect_;
};

} // namespace aether::native_host
