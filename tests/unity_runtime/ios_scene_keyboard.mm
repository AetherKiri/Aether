// clang++ -std=c++17 -fobjc-arc -framework Foundation tests/unity_runtime/ios_scene_keyboard.mm -o /tmp/ios-keyboard
#include "../../bridge/unity_runtime/ios_scene_keyboard.h"
#include <cassert>
#include <initializer_list>

@interface UnityAppController : NSObject
- (void)initUnityWithScene:(id)scene;
@end
@implementation UnityAppController
- (void)initUnityWithScene:(id)scene {}
@end

static id delegate;
static int creations;
static int explicitStarts;

@interface KeyboardDelegate : NSObject
+ (id)Instance;
+ (void)Initialize;
@end
@implementation KeyboardDelegate
+ (id)Instance {
    if (!delegate) {
        delegate = [self new];
        ++creations;
    }
    return delegate;
}
+ (void)Initialize {
    assert(!delegate);
    ++explicitStarts;
    [self Instance];
}
@end

int main() {
    @autoreleasepool {
        for (bool earlyLayout : {false, true}) {
            delegate = nil;
            creations = 0;
            {
                aether::unity::SceneKeyboardStartup startup(NSBundle.mainBundle);
                if (earlyLayout) [KeyboardDelegate Instance];
                [KeyboardDelegate Initialize];
                assert(delegate && creations == 1 && explicitStarts == 0);
            }
        }
        delegate = nil;
        [KeyboardDelegate Initialize];
        assert(explicitStarts == 1);
    }
}
