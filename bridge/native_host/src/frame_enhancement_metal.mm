#include "frame_enhancement_metal.h"
#include "aether/native_host/frame_output_apple.h"

#include <nlohmann/json.hpp>

#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
#include "NativeFrameEffectPlan.h"
#include "metal_provider_fragment.h"

#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <os/proc.h>
#endif

#include <algorithm>
#include <array>
#include <limits>
#include <unordered_map>
#include <utility>
#endif

namespace aether::native_host {

#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
namespace {
using namespace aether::frame_effects;

struct PixelLayout {
    MTLPixelFormat format;
    uint32_t bytes;
};

PixelLayout Layout(FixedFrameFormat format) {
    switch (format) {
        case FixedFrameFormat::Rgba8: return {MTLPixelFormatRGBA8Unorm, 4};
        case FixedFrameFormat::Rgba16Float: return {MTLPixelFormatRGBA16Float, 8};
#if defined(AETHER_NATIVE_HOST_WITH_NEURAL_FRAME_EFFECTS)
        case FixedFrameFormat::R16Float: return {MTLPixelFormatR16Float, 2};
#endif
    }
    return {MTLPixelFormatInvalid, 0};
}

uint64_t RowBytes(const FrameEffectTexture &texture) {
    return uint64_t{texture.size.width} * Layout(texture.format).bytes;
}

id<MTLTexture> Texture(id<MTLDevice> device, const FrameEffectTexture &texture) {
    const auto size = texture.size;
    const auto layout = Layout(texture.format);
    auto *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:layout.format width:size.width
        height:size.height mipmapped:NO];
    descriptor.storageMode = MTLStorageModePrivate;
    descriptor.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
#if defined(AETHER_NATIVE_HOST_WITH_NEURAL_FRAME_EFFECTS)
    if (texture.initial_data) {
        const auto row_bytes = RowBytes(texture);
        if (!row_bytes || !size.height || row_bytes > texture.initial_size / size.height ||
            row_bytes * size.height != texture.initial_size) return nil;
        descriptor.storageMode = MTLStorageModeShared;
        descriptor.usage = MTLTextureUsageShaderRead;
        auto result = [device newTextureWithDescriptor:descriptor];
        [result replaceRegion:MTLRegionMake2D(0, 0, size.width, size.height) mipmapLevel:0
                   withBytes:texture.initial_data bytesPerRow:row_bytes];
        return result;
    }
#endif
    return [device newTextureWithDescriptor:descriptor];
}

size_t OutputBinding(const FrameEffectDispatch &dispatch) {
#if defined(AETHER_NATIVE_HOST_WITH_NEURAL_FRAME_EFFECTS)
    return dispatch.output_binding;
#else
    return dispatch.inputs.size();
#endif
}

size_t InputBinding(size_t input, size_t output_binding) {
    return input + (input >= output_binding);
}

bool FitsWorkingSet(id<MTLDevice> device, const FrameEffectPlan &plan) {
    uint64_t remaining = std::numeric_limits<uint64_t>::max();
    if (@available(macOS 10.13, iOS 16.0, *)) {
        const auto recommended = device.recommendedMaxWorkingSetSize;
        const auto allocated = device.currentAllocatedSize;
        if (recommended) remaining = allocated < recommended ? recommended - allocated : 0;
    }
#if TARGET_OS_IOS
    const uint64_t process_memory = os_proc_available_memory();
    if (process_memory) remaining = std::min(remaining, process_memory);
#endif
    for (const auto &texture : plan.scratch) {
        const auto row_bytes = RowBytes(texture);
        if (!row_bytes || texture.size.height > remaining / row_bytes) return false;
        remaining -= row_bytes * texture.size.height;
    }
    return true;
}

} // namespace

struct AppleFrameEnhancer::Effect {
    explicit Effect(GameFrameEnhancementSettings value)
        : settings(std::move(value)) {}

    id<MTLComputePipelineState> Pipeline(id<MTLDevice> device, const FrameEffectDispatch &dispatch) {
        const auto cached = pipelines.find(dispatch.glsl);
        if (cached != pipelines.end()) return cached->second;
        const auto output = OutputBinding(dispatch);
        if (dispatch.inputs.size() > 16 || output > dispatch.inputs.size()) return nil;
        uint32_t sampled = 0;
        for (size_t index = 0; index < dispatch.inputs.size(); ++index) {
            if (dispatch.inputs[index].sampled) sampled |= 1u << InputBinding(index, output);
        }
        const auto source = TranslateMetalFrameEffect(dispatch.glsl, dispatch.inputs.size(), output, sampled);
        id<MTLComputePipelineState> pipeline = nil;
        if (source) {
            auto *options = [MTLCompileOptions new];
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 150000 || __IPHONE_OS_VERSION_MAX_ALLOWED >= 180000
            if (@available(macOS 15.0, iOS 18.0, *)) {
                options.mathMode = MTLMathModeSafe;
                options.mathFloatingPointFunctions = MTLMathFloatingPointFunctionsPrecise;
            } else
#endif
            {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
                options.fastMathEnabled = NO;
#pragma clang diagnostic pop
            }
            auto text = [NSString stringWithUTF8String:source->c_str()];
            auto library = [device newLibraryWithSource:text options:options error:nullptr];
            auto function = [library newFunctionWithName:@"aether_frame_effect"];
            if (function) pipeline = [device newComputePipelineStateWithFunction:function error:nullptr];
        }
        pipelines.emplace(dispatch.glsl, pipeline);
        return pipeline;
    }

    bool Prepare(id<MTLDevice> device, FixedFrameSize input, FixedFrameSize target) {
        const std::array<uint32_t, 4> next{input.width, input.height, target.width, target.height};
        if (dimensions != next) {
            auto next_plan = PlanFrameEffects(input, target, settings.kind, settings.mode, settings.custom_chain);
            std::vector<id<MTLTexture>> next_scratch(next_plan ? next_plan->scratch.size() : 0, nil);
            scratch = std::move(next_scratch);
            if (next_plan && !FitsWorkingSet(device, *next_plan)) {
                next_plan.reset();
                scratch.clear();
            }
            plan = std::move(next_plan);
            dimensions = next;
        }
        if (!plan) return false;
        for (size_t index = 0; index < scratch.size(); ++index) {
            if (!scratch[index]) scratch[index] = Texture(device, plan->scratch[index]);
            if (!scratch[index]) {
                scratch.clear();
                plan.reset();
                return false;
            }
        }
        return true;
    }

    id<MTLSamplerState> NearestSampler(id<MTLDevice> device) {
        if (!nearest_sampler) {
            auto *descriptor = [MTLSamplerDescriptor new];
            descriptor.minFilter = MTLSamplerMinMagFilterNearest;
            descriptor.magFilter = MTLSamplerMinMagFilterNearest;
            descriptor.sAddressMode = MTLSamplerAddressModeClampToEdge;
            descriptor.tAddressMode = MTLSamplerAddressModeClampToEdge;
            nearest_sampler = [device newSamplerStateWithDescriptor:descriptor];
        }
        return nearest_sampler;
    }

    GameFrameEnhancementSettings settings;
    std::array<uint32_t, 4> dimensions{};
    std::optional<FrameEffectPlan> plan;
    std::unordered_map<const char *, id<MTLComputePipelineState>> pipelines;
    std::vector<id<MTLTexture>> scratch;
    id<MTLSamplerState> nearest_sampler = nil;
};

#else
struct AppleFrameEnhancer::Effect {};
#endif

AppleFrameEnhancer::AppleFrameEnhancer() = default;
AppleFrameEnhancer::~AppleFrameEnhancer() = default;

void AppleFrameEnhancer::Configure(GameFrameEnhancementSettings settings) {
    effect_.reset();
#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
    try {
        if (PlanFrameEffects({1, 1}, {1, 1}, settings.kind, settings.mode, settings.custom_chain)) {
            effect_ = std::make_unique<Effect>(std::move(settings));
        }
    } catch (...) {
        // An optional effect can fall back before the first frame.
    }
#else
    (void)settings;
#endif
}

bool AppleFrameEnhancer::IsEnabled() const {
    return effect_ != nullptr;
}

void AppleFrameEnhancer::Disable() {
    effect_.reset();
}

id<MTLTexture> AppleFrameEnhancer::Encode(id<MTLCommandBuffer> commands, id<MTLTexture> source,
                                       aether_frame_output_size target_size) {
#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
    if (!effect_ || !commands || !source || commands.device != source.device ||
        (source.pixelFormat != MTLPixelFormatRGBA8Unorm && source.pixelFormat != MTLPixelFormatBGRA8Unorm))
        return nil;
    try {
        const FixedFrameSize input{static_cast<uint32_t>(source.width), static_cast<uint32_t>(source.height)};
        const FixedFrameSize target{target_size.width, target_size.height};
        if (!effect_->Prepare(commands.device, input, target)) return nil;
        const auto &plan = *effect_->plan;
        const auto texture = [&](size_t id) {
            return id == 0 ? source : effect_->scratch[plan.texture_slots[id]];
        };

        for (const auto &stage : plan.dispatches) {
            auto pipeline = effect_->Pipeline(commands.device, stage);
            if (!pipeline) return nil;
            auto encoder = [commands computeCommandEncoder];
            if (!encoder) return nil;
            [encoder setComputePipelineState:pipeline];
            const auto output = OutputBinding(stage);
            for (size_t index = 0; index < stage.inputs.size(); ++index) {
                const auto &binding = stage.inputs[index];
                const auto slot = InputBinding(index, output);
                [encoder setTexture:texture(binding.texture) atIndex:slot];
                if (binding.sampled) {
                    auto sampler = effect_->NearestSampler(commands.device);
                    if (!sampler) {
                        [encoder endEncoding];
                        return nil;
                    }
                    [encoder setSamplerState:sampler atIndex:slot];
                }
            }
            [encoder setTexture:texture(stage.output) atIndex:output];
            constexpr NSUInteger tile = 8;
            const auto groups = MTLSizeMake((stage.size.width + tile - 1) / tile,
                                           (stage.size.height + tile - 1) / tile, 1);
            [encoder dispatchThreadgroups:groups threadsPerThreadgroup:MTLSizeMake(tile, tile, 1)];
            [encoder endEncoding];
        }
        return texture(plan.output);
    } catch (...) {
        return nil;
    }
#else
    (void)commands;
    (void)source;
    (void)target_size;
    return nil;
#endif
}

} // namespace aether::native_host

extern "C" const char *aether_frame_output_apple_enhancement_capabilities_json(void) {
    using namespace aether::native_host;
    try {
#if defined(AETHER_NATIVE_HOST_WITH_FRAME_EFFECTS)
        static const auto json = FrameEnhancementCapabilitiesJson([](const GameFrameEnhancementSettings &settings) {
            return aether::frame_effects::PlanFrameEffects({1, 1}, {1, 1}, settings.kind, settings.mode,
                                                         settings.custom_chain).has_value();
        }).dump();
#else
        static const auto json = FrameEnhancementCapabilitiesJson(nullptr).dump();
#endif
        return json.c_str();
    } catch (...) {
        return nullptr;
    }
}
