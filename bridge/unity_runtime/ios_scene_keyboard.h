#pragma once

#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>

namespace aether::unity {

// The scene-based trampoline lays out the Unity view before it sends
// +Initialize. Layout may have already called +Instance, which creates the
// same delegate on demand. +Initialize asserts if that instance exists.
// Scope the lazy initializer to the synchronous launch of this player.
class SceneKeyboardStartup {
    Method initialize_ = nullptr;
    IMP previous_ = nullptr;

    static void ensureInstance(id delegate, SEL) {
        using Getter = id (*)(id, SEL);
        (void)reinterpret_cast<Getter>(objc_msgSend)(delegate, sel_registerName("Instance"));
    }

public:
    explicit SceneKeyboardStartup(NSBundle *player) {
        Class controller = [player classNamed:@"UnityAppController"];
        if (!class_getInstanceMethod(controller, sel_registerName("initUnityWithScene:"))) return;
        Class keyboard = [player classNamed:@"KeyboardDelegate"];
        Method init = class_getClassMethod(keyboard, sel_registerName("Initialize"));
        Method instance = class_getClassMethod(keyboard, sel_registerName("Instance"));
        if (!init || !instance || method_getNumberOfArguments(init) != 2 ||
            method_getNumberOfArguments(instance) != 2 || method_getTypeEncoding(init)[0] != 'v' ||
            method_getTypeEncoding(instance)[0] != '@') return;
        initialize_ = init;
        previous_ = method_setImplementation(initialize_, reinterpret_cast<IMP>(ensureInstance));
    }

    SceneKeyboardStartup(const SceneKeyboardStartup&) = delete;
    SceneKeyboardStartup& operator=(const SceneKeyboardStartup&) = delete;
    ~SceneKeyboardStartup() {
        if (previous_) method_setImplementation(initialize_, previous_);
    }
};

} // namespace aether::unity
