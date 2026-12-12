// Entry points shared with Aether's embedded UnityFramework host.
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#include <algorithm>
#include <cmath>
#include <csignal>
#include <cstdint>
#include <cstring>
#include <vector>
#define BCDEC_IMPLEMENTATION
#define BCDEC_STATIC
#include "../../packages/AetherUnity/_poc/native/emuimport/bcdec.h"
#include "UnityAppController.h"
#include "RegisterFeatures.h"
#if __has_include("RegisterMonoModules.h")
#include "RegisterMonoModules.h"
#endif
#include "Unity/UnityInterface.h"

void UnityInitTrampoline();
extern bool _unityAppReady;
extern "C" void AetherUnitySetGameWindow(UIWindow *);
#ifdef AETHER_UNITY_MODERN_TRAMPOLINE
extern "C" void UnitySetExecuteMachHeader(const void *header);
#endif
const char *AppControllerClassName = "UnityAppController";
static __weak UIWindowScene *hostScene;

extern "C" NSUInteger AetherUnityMetalUploadFormat(NSUInteger format, bool srgb, int *uploadFormat) {
    // CoreSimulator's Metal device rejects the packed 16-bit iOS formats.
    // The player expands the original pixels into the selected destination.
#if TARGET_OS_SIMULATOR
    switch (format) {
        case MTLPixelFormatB5G6R5Unorm:
        case MTLPixelFormatA1BGR5Unorm:
        case MTLPixelFormatABGR4Unorm:
        case MTLPixelFormatBGR5A1Unorm:
            *uploadFormat = 4; // Unity TextureFormat.RGBA32
            return srgb ? MTLPixelFormatRGBA8Unorm_sRGB : MTLPixelFormatRGBA8Unorm;
    }
#endif
    return format;
}

namespace {
inline void writeRGBA8Pixel(uint8_t *dst, size_t index, int dstFormat, const uint8_t rgba[4]) {
    switch (dstFormat) {
        case 4: // RGBA32
            std::memcpy(dst + index * 4, rgba, 4);
            break;
        case 5: { // ARGB32
            uint8_t *p = dst + index * 4;
            p[0] = rgba[3]; p[1] = rgba[0]; p[2] = rgba[1]; p[3] = rgba[2];
            break;
        }
        case 14: { // BGRA32
            uint8_t *p = dst + index * 4;
            p[0] = rgba[2]; p[1] = rgba[1]; p[2] = rgba[0]; p[3] = rgba[3];
            break;
        }
        case 3: { // RGB24
            uint8_t *p = dst + index * 3;
            p[0] = rgba[0]; p[1] = rgba[1]; p[2] = rgba[2];
            break;
        }
        case 7: { // RGB565
            uint16_t v = uint16_t(((rgba[0] >> 3) << 11) | ((rgba[1] >> 2) << 5) | (rgba[2] >> 3));
            std::memcpy(dst + index * 2, &v, 2);
            break;
        }
        case 13: { // RGBA4444
            uint16_t v = uint16_t(((rgba[0] >> 4) << 12) | ((rgba[1] >> 4) << 8) | ((rgba[2] >> 4) << 4) | (rgba[3] >> 4));
            std::memcpy(dst + index * 2, &v, 2);
            break;
        }
        default: break;
    }
}

inline uint8_t floatToUnorm8(float v) {
    if (!(v > 0.0f)) return 0;
    if (v >= 1.0f) return 255;
    return uint8_t(v * 255.0f + 0.5f);
}
}

// Unity's iOS SDK prints a decompression warning for desktop DXT/BC formats but
// omits BC1/BC3/BC4/BC5/BC6H/BC7 from DecompressNativeTextureFormat, leaving
// the upload buffer zeroed (black). Decode those block formats on the fly here.
extern "C" bool AetherUnityDecompressBCTexture(int srcFormat, int dstFormat,
                                               int srcWidth, int srcHeight, const void *srcData,
                                               int dstWidth, int dstHeight, void *dstData) {
    if (!srcData || !dstData || srcWidth <= 0 || srcHeight <= 0 || dstWidth <= 0 || dstHeight <= 0)
        return false;
    size_t blockSize = 0;
    switch (srcFormat) {
        case 10: blockSize = BCDEC_BC1_BLOCK_SIZE; break;  // DXT1
        case 12: blockSize = BCDEC_BC3_BLOCK_SIZE; break;  // DXT5
        case 24: blockSize = BCDEC_BC6H_BLOCK_SIZE; break; // BC6H
        case 25: blockSize = BCDEC_BC7_BLOCK_SIZE; break;  // BC7
        case 26: blockSize = BCDEC_BC4_BLOCK_SIZE; break;  // BC4
        case 27: blockSize = BCDEC_BC5_BLOCK_SIZE; break;  // BC5
        default: return false;
    }

    const uint8_t *src = static_cast<const uint8_t *>(srcData);
    uint8_t *dst = static_cast<uint8_t *>(dstData);
    const size_t bw = (size_t(srcWidth) + 3) / 4;
    const size_t bh = (size_t(srcHeight) + 3) / 4;
    const bool sameSize = (srcWidth == dstWidth && srcHeight == dstHeight);

    if (srcFormat == 24) { // BC6H (HDR unsigned UF16)
        if (dstFormat == 17) { // RGBAHalf
            std::vector<uint16_t> temp;
            uint16_t *out = sameSize ? reinterpret_cast<uint16_t *>(dst)
                                     : (temp.resize(size_t(srcWidth) * size_t(srcHeight) * 4), temp.data());
            uint16_t block[16 * 3];
            for (size_t by = 0; by < bh; ++by) {
                for (size_t bx = 0; bx < bw; ++bx) {
                    bcdec_bc6h_half(src + (by * bw + bx) * blockSize, block, 4 * 3, 0);
                    for (size_t row = 0; row < 4 && by * 4 + row < size_t(srcHeight); ++row) {
                        for (size_t col = 0; col < 4 && bx * 4 + col < size_t(srcWidth); ++col) {
                            const uint16_t *p = &block[(row * 4 + col) * 3];
                            uint16_t *q = out + ((by * 4 + row) * size_t(srcWidth) + (bx * 4 + col)) * 4;
                            q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = 0x3C00; // 1.0h
                        }
                    }
                }
            }
            if (!sameSize) {
                uint16_t *scaled = reinterpret_cast<uint16_t *>(dst);
                for (int y = 0; y < dstHeight; ++y) {
                    size_t sy = size_t(y) * size_t(srcHeight) / size_t(dstHeight);
                    for (int x = 0; x < dstWidth; ++x) {
                        size_t sx = size_t(x) * size_t(srcWidth) / size_t(dstWidth);
                        std::memcpy(scaled + (size_t(y) * size_t(dstWidth) + size_t(x)) * 4,
                                    out + (sy * size_t(srcWidth) + sx) * 4, 8);
                    }
                }
            }
            return true;
        }
        if (dstFormat == 20) { // RGBAFloat
            std::vector<float> temp;
            float *out = sameSize ? reinterpret_cast<float *>(dst)
                                  : (temp.resize(size_t(srcWidth) * size_t(srcHeight) * 4), temp.data());
            float block[16 * 3];
            for (size_t by = 0; by < bh; ++by) {
                for (size_t bx = 0; bx < bw; ++bx) {
                    bcdec_bc6h_float(src + (by * bw + bx) * blockSize, block, 4 * 3, 0);
                    for (size_t row = 0; row < 4 && by * 4 + row < size_t(srcHeight); ++row) {
                        for (size_t col = 0; col < 4 && bx * 4 + col < size_t(srcWidth); ++col) {
                            const float *p = &block[(row * 4 + col) * 3];
                            float *q = out + ((by * 4 + row) * size_t(srcWidth) + (bx * 4 + col)) * 4;
                            q[0] = p[0]; q[1] = p[1]; q[2] = p[2]; q[3] = 1.0f;
                        }
                    }
                }
            }
            if (!sameSize) {
                float *scaled = reinterpret_cast<float *>(dst);
                for (int y = 0; y < dstHeight; ++y) {
                    size_t sy = size_t(y) * size_t(srcHeight) / size_t(dstHeight);
                    for (int x = 0; x < dstWidth; ++x) {
                        size_t sx = size_t(x) * size_t(srcWidth) / size_t(dstWidth);
                        std::memcpy(scaled + (size_t(y) * size_t(dstWidth) + size_t(x)) * 4,
                                    out + (sy * size_t(srcWidth) + sx) * 4, 16);
                    }
                }
            }
            return true;
        }
        if (dstFormat != 4 && dstFormat != 5 && dstFormat != 14 && dstFormat != 3 && dstFormat != 7 && dstFormat != 13)
            return false;
        std::vector<uint8_t> rgba(size_t(srcWidth) * size_t(srcHeight) * 4);
        float block[16 * 3];
        for (size_t by = 0; by < bh; ++by) {
            for (size_t bx = 0; bx < bw; ++bx) {
                bcdec_bc6h_float(src + (by * bw + bx) * blockSize, block, 4 * 3, 0);
                for (size_t row = 0; row < 4 && by * 4 + row < size_t(srcHeight); ++row) {
                    for (size_t col = 0; col < 4 && bx * 4 + col < size_t(srcWidth); ++col) {
                        const float *p = &block[(row * 4 + col) * 3];
                        uint8_t *q = rgba.data() + ((by * 4 + row) * size_t(srcWidth) + (bx * 4 + col)) * 4;
                        q[0] = floatToUnorm8(p[0]); q[1] = floatToUnorm8(p[1]);
                        q[2] = floatToUnorm8(p[2]); q[3] = 255;
                    }
                }
            }
        }
        for (int y = 0; y < dstHeight; ++y) {
            size_t sy = sameSize ? size_t(y) : size_t(y) * size_t(srcHeight) / size_t(dstHeight);
            for (int x = 0; x < dstWidth; ++x) {
                size_t sx = sameSize ? size_t(x) : size_t(x) * size_t(srcWidth) / size_t(dstWidth);
                writeRGBA8Pixel(dst, size_t(y) * size_t(dstWidth) + size_t(x), dstFormat,
                                rgba.data() + (sy * size_t(srcWidth) + sx) * 4);
            }
        }
        return true;
    }

    if (dstFormat != 4 && dstFormat != 5 && dstFormat != 14 && dstFormat != 3 && dstFormat != 7 && dstFormat != 13)
        return false;

    std::vector<uint8_t> temp;
    uint8_t *directRGBA = (sameSize && dstFormat == 4) ? dst : nullptr;
    if (!directRGBA && !sameSize) temp.resize(size_t(srcWidth) * size_t(srcHeight) * 4);
    alignas(8) uint8_t block[64];
    for (size_t by = 0; by < bh; ++by) {
        for (size_t bx = 0; bx < bw; ++bx) {
            const uint8_t *compressed = src + (by * bw + bx) * blockSize;
            if (srcFormat == 10) bcdec_bc1(compressed, block, 16);
            else if (srcFormat == 12) bcdec_bc3(compressed, block, 16);
            else if (srcFormat == 25) bcdec_bc7(compressed, block, 16);
            else if (srcFormat == 26) {
                uint8_t rblock[16];
                bcdec_bc4(compressed, rblock, 4);
                for (int i = 0; i < 16; ++i) {
                    block[i * 4 + 0] = rblock[i]; block[i * 4 + 1] = 0;
                    block[i * 4 + 2] = 0; block[i * 4 + 3] = 255;
                }
            } else {
                uint8_t rgblock[32];
                bcdec_bc5(compressed, rgblock, 8);
                for (int i = 0; i < 16; ++i) {
                    block[i * 4 + 0] = rgblock[i * 2 + 0]; block[i * 4 + 1] = rgblock[i * 2 + 1];
                    block[i * 4 + 2] = 0; block[i * 4 + 3] = 255;
                }
            }
            for (size_t row = 0; row < 4 && by * 4 + row < size_t(srcHeight); ++row) {
                size_t cols = std::min<size_t>(4, size_t(srcWidth) - bx * 4);
                size_t y = by * 4 + row;
                if (directRGBA) {
                    std::memcpy(directRGBA + (y * size_t(srcWidth) + bx * 4) * 4, block + row * 16, cols * 4);
                } else if (sameSize) {
                    for (size_t col = 0; col < cols; ++col)
                        writeRGBA8Pixel(dst, y * size_t(dstWidth) + bx * 4 + col, dstFormat, block + row * 16 + col * 4);
                } else {
                    std::memcpy(temp.data() + (y * size_t(srcWidth) + bx * 4) * 4, block + row * 16, cols * 4);
                }
            }
        }
    }
    if (!sameSize) {
        for (int y = 0; y < dstHeight; ++y) {
            size_t sy = size_t(y) * size_t(srcHeight) / size_t(dstHeight);
            for (int x = 0; x < dstWidth; ++x) {
                size_t sx = size_t(x) * size_t(srcWidth) / size_t(dstWidth);
                writeRGBA8Pixel(dst, size_t(y) * size_t(dstWidth) + size_t(x), dstFormat,
                                temp.data() + (sy * size_t(srcWidth) + sx) * 4);
            }
        }
    }
    return true;
}

#ifdef AETHER_UNITY_MODERN_TRAMPOLINE
extern "C" int AetherUnityGetTextureFormat(int) asm("__Z16GetTextureFormat14GraphicsFormat");
extern "C" bool AetherUnityDecompressBCGraphicsTexture(int srcGfx, int dstGfx, int sw, int sh, const void *src,
                                                       int dw, int dh, void *dst) {
    return AetherUnityDecompressBCTexture(AetherUnityGetTextureFormat(srcGfx),
                                          AetherUnityGetTextureFormat(dstGfx),
                                          sw, sh, src, dw, dh, dst);
}
#ifdef AETHER_UNITY_WRAP_DECOMPRESS_GRAPHICS
extern "C" bool AetherOrigNativeTexture(int, int, int, int, const void *, int, int, void *)
    asm("__Z23AetherOrigNativeTexture14GraphicsFormatS_iiPKjiiPj");
extern "C" bool AetherWrapDecompressNativeTexture(int srcGfx, int dstGfx, int sw, int sh, const void *src,
                                                  int dw, int dh, void *dst)
    asm("__Z23DecompressNativeTexture14GraphicsFormatS_iiPKjiiPj");
extern "C" bool AetherWrapDecompressNativeTexture(int srcGfx, int dstGfx, int sw, int sh, const void *src,
                                                  int dw, int dh, void *dst) {
    if (AetherOrigNativeTexture(srcGfx, dstGfx, sw, sh, src, dw, dh, dst)) return true;
    return AetherUnityDecompressBCGraphicsTexture(srcGfx, dstGfx, sw, sh, src, dw, dh, dst);
}
#endif
#endif

// Used only by the render-surface allocator in the legacy Unity player.
// Depth/stencil and multisample attachments require GPU-private storage on
// current Metal devices. Unity can still explicitly select memoryless storage.
@interface MTLTextureDescriptor (AetherLegacyRenderSurface)
- (void)aetherSetRenderPixelFormat:(MTLPixelFormat)format;
- (void)aetherSetRenderSampleCount:(NSUInteger)count;
@end
@implementation MTLTextureDescriptor (AetherLegacyRenderSurface)
- (void)aetherSetRenderPixelFormat:(MTLPixelFormat)format {
    self.pixelFormat = format;
    switch (format) {
        case MTLPixelFormatDepth16Unorm:
        case MTLPixelFormatDepth32Float:
        case MTLPixelFormatStencil8:
        case MTLPixelFormatDepth32Float_Stencil8:
            if (self.storageMode == MTLStorageModeShared) self.storageMode = MTLStorageModePrivate;
            break;
        default: break;
    }
}
- (void)aetherSetRenderSampleCount:(NSUInteger)count {
    self.sampleCount = count;
    if (count > 1 && self.storageMode == MTLStorageModeShared) self.storageMode = MTLStorageModePrivate;
}
@end

extern "C" UIWindow *AetherUnityCreatePlayerWindow(void) {
    UIWindowScene *scene = hostScene;
    if (scene) return [[UIWindow alloc] initWithWindowScene:scene];
    return [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
}

@interface AETHER_UNITY_FRAMEWORK : NSObject
@end

@implementation AETHER_UNITY_FRAMEWORK {
    UnityAppController *_controller;
}
+ (instancetype)getInstance {
    static AETHER_UNITY_FRAMEWORK *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [self new]; });
    return instance;
}
- (UnityAppController *)appController { return _controller; }
- (void)setHostWindow:(UIWindow *)window { hostScene = window.windowScene; }
- (void)setExecuteHeader:(const void *)header {
#ifdef AETHER_UNITY_MODERN_TRAMPOLINE
    UnitySetExecuteMachHeader(header);
#endif
}
- (void)runEmbeddedWithArgc:(int)argc argv:(char **)argv appLaunchOpts:(NSDictionary *)options {
#ifndef AETHER_UNITY_MODERN_TRAMPOLINE
    UnityInitStartupTime();
#endif
    UnityInitTrampoline();
    UnityInitRuntime(argc, argv);
#ifndef AETHER_UNITY_MODERN_TRAMPOLINE
    RegisterMonoModules();
#endif
    RegisterFeatures();
#ifdef AETHER_UNITY_MODERN_TRAMPOLINE
    std::signal(SIGPIPE, SIG_IGN);
#endif
    _controller = [UnityAppController new];
    UIApplication *app = UIApplication.sharedApplication;
    [_controller application:app didFinishLaunchingWithOptions:options];
    AetherUnitySetGameWindow(_controller.window);
#ifdef AETHER_UNITY_MODERN_TRAMPOLINE
    [_controller applicationWillEnterForeground:app];
    // Unity 2020.3+ initializes g_PlayerIsFocused = true, making startUnity:'s
    // UnitySetPlayerFocus(1) a no-op so MonoBehaviours gating input on
    // OnApplicationFocus(true) never receive initial focus until a background/
    // foreground cycle. Clear focus before applicationDidBecomeActive: so Unity
    // transitions false -> true and dispatches OnApplicationFocus(true).
    if (_unityAppReady) UnitySetPlayerFocus(0);
#endif
    [_controller applicationDidBecomeActive:app];
#if defined(AETHER_UNITY_MODERN_TRAMPOLINE) && defined(UNITY_VERSION_VER) && UNITY_VERSION_VER >= 2021
    UnitySendEmbeddedLaunchEvent(1);
#endif
}
- (void)showUnityWindow { [_controller.window makeKeyAndVisible]; }
- (void)pause:(BOOL)pause { if (_unityAppReady) UnityPause(pause); }
@end
