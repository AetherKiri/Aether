#import <FlutterMacOS/FlutterMacOS.h>
#import "../../../../bridge/native_host/include/aether/native_host/video_catalog.h"
#import "../../../../bridge/native_host/include/aether/native_host/video_session.h"
#import "../../../../bridge/native_host/include/aether/native_host/flash_session.h"
#import "../../../../bridge/native_host/include/aether/native_host/tyrano_launch.h"
#import "../../../../bridge/tyrano_runtime/apple/tyrano_webview.h"
#import "../../../../bridge/native_host/include/aether/native_host/renpy_launch.h"
#import "../../../../bridge/renpy_runtime/apple/renpy_appkit.h"

@interface AetherNativePlayer : NSObject <FlutterPlugin, FlutterTexture>
+ (instancetype)registerPlayerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar
    NS_SWIFT_NAME(registerPlayer(with:));
- (void)finishPlayback:(void (^)(void))completed;
- (void)interruptScrollMomentum;
- (void)recordWheelEvent:(NSEvent *)event NS_SWIFT_NAME(recordWheelEvent(_:));
- (void)fullscreenTransitionFailedForWindow:(NSWindow *)window
    NS_SWIFT_NAME(fullscreenTransitionFailed(for:));
@end
