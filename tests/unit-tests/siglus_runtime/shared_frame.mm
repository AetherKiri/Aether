#include "siglus_ffi.h"
#include "siglus_runtime.h"
#include "siglus_shared_frame.h"

#include <catch2/catch_test_macros.hpp>
#import <Metal/Metal.h>

// Only the producer is synthetic. SharedFrame allocates real IOSurfaces and
// Metal textures, without linking the Rust engine or a KiriKiri renderer.
extern "C" void *siglus_ak_metal_device(void *handle) { return handle; }
extern "C" void siglus_ak_clear_metal_targets(void *) {}
extern "C" int32_t siglus_ak_metal_target_ready(void *, void *) { return 1; }
extern "C" int32_t siglus_ak_select_metal_target(void *, void *texture, uint32_t, uint32_t) {
    return texture ? SIGLUS_AK_OK : SIGLUS_AK_INVALID_ARGUMENT;
}

TEST_CASE("Siglus can fall back without an Apple texture bridge") {
    using namespace aetherkiri::siglus;
    RegisterSharedFrameCallbacks({});
    SharedFrame frame;
    CHECK_FALSE(frame.begin(nullptr, 16, 16));
    CHECK_FALSE(frame.publish(1));
}

TEST_CASE("Siglus publishes and releases the host's Apple textures") {
    using namespace aetherkiri::siglus;
    @autoreleasepool {
        id<MTLDevice> device = MTLCreateSystemDefaultDevice();
        if (!device) SKIP("Metal is unavailable");
        struct Cleanup {
            id<MTLDevice> device;
            ~Cleanup() {
                RegisterSharedFrameCallbacks({});
                [device release];
            }
        } cleanup{device};

        static uint64_t imported, published, released, prepared;
        imported = published = released = prepared = 0;
        RegisterSharedFrameCallbacks({
            [](uint64_t) { ++released; },
            [](void *buffer, uint32_t width, uint32_t height) -> uint64_t {
                return buffer && width == 16 && height == 16 ? ++imported : 0;
            },
            [](uint64_t) { ++prepared; return true; },
            [](uint64_t texture) { published = texture; return true; }});
        SharedFrame frame;
        for (uint64_t i = 1; i <= 4; ++i) {
            REQUIRE(frame.begin((__bridge void *)device, 16, 16));
            REQUIRE(frame.publish(i));
            uint64_t texture, serial;
            uint32_t width, height;
            REQUIRE(frame.get(&texture, &width, &height, &serial));
            CHECK(texture == published);
            CHECK(serial == i);
        }
        CHECK(imported == 3);
        CHECK(prepared > 0);
        frame.reset((__bridge void *)device);
        CHECK(released == imported);
    }
}
