// Entry points shared with Aether's embedded UnityFramework host.
#import <UIKit/UIKit.h>
#include "UnityAppController.h"
#include "RegisterFeatures.h"
#include "RegisterMonoModules.h"
#include "Unity/UnityInterface.h"

void UnityInitTrampoline();
const char *AppControllerClassName = "UnityAppController";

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
    for (UIScene *scene in app.connectedScenes) {
        if (scene.activationState == UISceneActivationStateForegroundActive && [scene isKindOfClass:UIWindowScene.class]) {
            _controller.window.windowScene = (UIWindowScene *)scene;
            break;
        }
    }
    [_controller applicationDidBecomeActive:app];
}
- (void)showUnityWindow { [_controller.window makeKeyAndVisible]; }
- (void)pause:(BOOL)pause { UnityPause(pause); }
@end
