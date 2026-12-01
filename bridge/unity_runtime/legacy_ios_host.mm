// Entry points shared with Aether's embedded UnityFramework host.
#import <UIKit/UIKit.h>
#import <Metal/Metal.h>
#include "UnityAppController.h"
#include "RegisterFeatures.h"
#include "RegisterMonoModules.h"
#include "Unity/UnityInterface.h"

void UnityInitTrampoline();
extern bool _unityAppReady;
extern "C" void AetherUnitySetGameWindow(UIWindow *);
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
- (void)setExecuteHeader:(const void *)header {}
- (void)runEmbeddedWithArgc:(int)argc argv:(char **)argv appLaunchOpts:(NSDictionary *)options {
    UnityInitStartupTime();
    UnityInitTrampoline();
    UnityInitRuntime(argc, argv);
    RegisterMonoModules();
    RegisterFeatures();
    _controller = [UnityAppController new];
    UIApplication *app = UIApplication.sharedApplication;
    [_controller application:app didFinishLaunchingWithOptions:options];
    AetherUnitySetGameWindow(_controller.window);
    [_controller applicationDidBecomeActive:app];
}
- (void)showUnityWindow { [_controller.window makeKeyAndVisible]; }
- (void)pause:(BOOL)pause { if (_unityAppReady) UnityPause(pause); }
@end
