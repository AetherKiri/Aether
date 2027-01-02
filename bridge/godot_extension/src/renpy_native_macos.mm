#include "renpy_native.h"
#include "renpy_interpreter.h"
// The SDL host still restores Ren'Py's OpenGL context around each step.
#define GL_SILENCE_DEPRECATION
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <cstdlib>
#include <string>
#include <vector>

static void *runtime;
static int (*python_run)(const char *);
static RenpyInterpreter interpreters[3];
static void (*set_bounds)(int, int);
static void (*activate_context)();
static bool (*select_adapter)(void *);
static void OnUI(dispatch_block_t block) {
    if (NSThread.isMainThread) block(); else dispatch_sync(dispatch_get_main_queue(), block);
}
static NSString *Literal(id value) {
    return [[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingWithoutEscapingSlashes error:nil] encoding:NSUTF8StringEncoding];
}

// Keep the adopted SDK view visual-only. Godot owns input and the toolbar;
// forwarding through its event stream also works with touch and virtual keys.
@interface AetherRenpyContainer : NSView
@end
@implementation AetherRenpyContainer
- (NSView *)hitTest:(NSPoint)point { return nil; }
@end

@interface AetherRenpyNativeHost : NSObject
@property(nonatomic, strong) NSView *parent;
@property(nonatomic, strong) NSView *view;
@property(nonatomic, weak) NSWindow *window;
@property(nonatomic, weak) NSResponder *previousResponder;
@property(nonatomic, strong) NSMutableArray *input;
@property(nonatomic) BOOL stepping;
@end
@implementation AetherRenpyNativeHost
@end
static AetherRenpyNativeHost *active;

static void Adopt(void *window) {
    if (!active) return;
    // SDL 2.0.20 SysWMinfo: version, subsystem, then the Cocoa NSWindow.
    struct WMInfo { unsigned char version[3]; unsigned char padding; int subsystem; void *data[32]; } info = {{2, 0, 20}};
    auto wm = reinterpret_cast<int (*)(void *, void *)>(dlsym(runtime, "SDL_GetWindowWMInfo"));
    void *native = wm && wm(window, &info) ? info.data[0] :
        renpy_window_property(runtime, window, "SDL.window.cocoa.window");
    if (!native) return;
    NSWindow *helper = (__bridge NSWindow *)native;
    active.view = helper.contentView;
    [active.view removeFromSuperview];
    helper.contentView = [[NSView alloc] initWithFrame:active.view.bounds];
    active.view.frame = active.parent.bounds;
    active.view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [active.parent addSubview:active.view];
}

extern "C" void *aether_renpy_native_open(uint64_t native, const char *sdkPath, const char *manifestPath,
    const char *bootstrapPath, const char *greenletPath, char **outError) {
    __block void *result = nullptr;
    OnUI(^{
        if (outError) *outError = nullptr;
        auto fail = [&](NSString *message) {
            if (outError) *outError = strdup(message.UTF8String);
        };
        if (active) { fail(@"A Ren'Py session is already open"); return; }
        NSString *sdk = @(sdkPath);
        int major = renpy_major(sdkPath);
        bool legacy = major < 8;
        auto &vm = interpreters[major - 6];
        if (vm.library && (!vm.ready || vm.path != sdkPath)) { fail(@"Restart Aether before replacing a loaded SDK"); return; }
        runtime = vm.library;
        python_run = vm.run;
        NSWindow *window = (__bridge NSWindow *)(reinterpret_cast<void *>(native));
        if (!window.contentView) { fail(@"The Aether window is unavailable"); return; }
        AetherRenpyNativeHost *host = [AetherRenpyNativeHost new];
        host.window = window; host.previousResponder = window.firstResponder;
        host.parent = [[AetherRenpyContainer alloc] initWithFrame:window.contentView.bounds];
        host.input = [NSMutableArray new];
        [window.contentView addSubview:host.parent];
        active = host;
        if (!runtime) {
            NSString *library = [sdk stringByAppendingPathComponent:legacy ? @"lib/py2-mac-universal/librenpython.dylib" : @"lib/py3-mac-universal/librenpython.dylib"];
            Dl_info own;
            dladdr(reinterpret_cast<void *>(&aether_renpy_native_open), &own);
            NSString *hook = [[@(own.dli_fname) stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"libaether_renpy_sdl_hook.dylib"];
            if (![NSFileManager.defaultManager fileExistsAtPath:hook]) { fail(@"The native Ren'Py SDL adapter is missing"); active = nil; [host.parent removeFromSuperview]; return; }
            const char *variable = legacy ? "SDL_DYNAMIC_API" : "SDL3_DYNAMIC_API";
            NSString *previous = getenv(variable) ? @(getenv(variable)) : nil;
            struct RestoreEnvironment {
                const char *variable;
                NSString *value;
                ~RestoreEnvironment() { if (value) setenv(variable, value.UTF8String, 1); else unsetenv(variable); }
            } restore{variable, previous};
            setenv(variable, hook.UTF8String, 1);
            setenv("AETHER_RENPY_NATIVE_LIBRARY", library.UTF8String, 1);
            setenv("AETHER_RENPY_NATIVE_ADOPT", std::to_string(reinterpret_cast<uintptr_t>(&Adopt)).c_str(), 1);
#if defined(__x86_64__)
            setenv("RENPY_PLATFORM", "mac-x86_64", 1);
#else
            setenv("RENPY_PLATFORM", "mac-arm64", 1);
#endif
            setenv("RENPY_GL_VSYNC", "0", 1);
            setenv("PYTHONUTF8", "1", 1);
            setenv("PYTHONDONTWRITEBYTECODE", "1", 1);
            runtime = dlopen(library.UTF8String, RTLD_NOW | (legacy ? RTLD_LOCAL : RTLD_GLOBAL));
            if (!runtime) { fail(@(dlerror())); active = nil; [host.parent removeFromSuperview]; return; }
            vm.library = runtime;
            vm.path = sdkPath;
            // The embedded SDK can ignore environment variables during preinit.
            if (!legacy) {
                if (auto utf8 = vm.symbol<int *>("Py_UTF8Mode")) *utf8 = 1;
            }
            auto init = reinterpret_cast<void (*)()>(dlsym(runtime, "init_librenpy"));
            auto set_path = reinterpret_cast<void (*)(const wchar_t *)>(dlsym(runtime, "Py_SetPath"));
            auto initialize = reinterpret_cast<void (*)()>(dlsym(runtime, "Py_Initialize"));
            auto program = reinterpret_cast<void (*)(const wchar_t *)>(dlsym(runtime, "Py_SetProgramName"));
            python_run = reinterpret_cast<int (*)(const char *)>(dlsym(runtime, "PyRun_SimpleString"));
            auto version = dlsym(runtime, "SDL_GetVersion");
            if (!init || (!legacy && (!set_path || !initialize || !program)) || !python_run || !version) {
                fail(@"The supplied runtime has an incompatible native API"); active = nil; [host.parent removeFromSuperview]; return;
            }
            unsigned char sdl[3] = {};
            int release = 0;
            if (legacy) reinterpret_cast<void (*)(unsigned char *)>(version)(sdl);
            else release = reinterpret_cast<int (*)()>(version)();
            if (previous) setenv(variable, previous.UTF8String, 1); else unsetenv(variable);
            void *adapter = dlopen(hook.UTF8String, RTLD_NOW | RTLD_NOLOAD);
            auto installed = adapter ? reinterpret_cast<bool (*)()>(dlsym(adapter, "aether_renpy_sdl_hook_installed")) : nullptr;
            set_bounds = adapter ? reinterpret_cast<void (*)(int, int)>(dlsym(adapter, "aether_renpy_sdl_bounds")) : nullptr;
            activate_context = adapter ? reinterpret_cast<void (*)()>(dlsym(adapter, "aether_renpy_sdl_activate")) : nullptr;
            select_adapter = adapter ? reinterpret_cast<bool (*)(void *)>(dlsym(adapter, "aether_renpy_sdl_select")) : nullptr;
            if (!installed || !installed() || !select_adapter || !select_adapter(runtime)) {
                fail(@"The SDK could not install its native view adapter"); active = nil; [host.parent removeFromSuperview]; return;
            }
            if (legacy ? (sdl[0] != 2 || sdl[1] != 0 || sdl[2] != 20) : release != 3004018) {
                fail(@"Unexpected Ren’Py SDL version"); active = nil; [host.parent removeFromSuperview]; return;
            }
            init();
            if (legacy) {
                if (!vm.initialize_legacy(library.stringByDeletingLastPathComponent.UTF8String, false)) {
                    fail(@"Cannot initialize the Python 2 runtime"); active = nil; [host.parent removeFromSuperview]; return;
                }
            } else {
                auto wide = [](NSString *value) {
                    NSUInteger length = [value lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / sizeof(wchar_t);
                    std::vector<wchar_t> result(length + 1);
                    [value getBytes:result.data() maxLength:length * sizeof(wchar_t) usedLength:nil encoding:NSUTF32LittleEndianStringEncoding options:0 range:NSMakeRange(0, value.length) remainingRange:nil];
                    return result;
                };
                auto paths = wide([NSString stringWithFormat:@"%@/lib/python3.12:%@/lib/py3-mac-universal", sdk, sdk]);
                auto executable = wide([sdk stringByAppendingPathComponent:@"lib/py3-mac-universal/python"]);
                set_path(paths.data()); program(executable.data()); initialize();
            }
            vm.run = python_run;
            vm.ready = true;
        }
        select_adapter(runtime);
        NSString *script = [NSString stringWithFormat:@"import sys;sys.path[:0]=%@;__import__('embedded').open_session(%@[0])",
            Literal(@[sdk, @(greenletPath), [@(bootstrapPath) stringByDeletingLastPathComponent]]), Literal(@[@(manifestPath)])];
        if (python_run(script.UTF8String)) { fail(@"Could not initialize the cooperative Ren'Py host"); active = nil; [host.parent removeFromSuperview]; return; }
        result = (__bridge_retained void *)host;
    });
    return result;
}
extern "C" bool aether_renpy_native_step(void *handle) {
    __block bool success = false;
    OnUI(^{
        if (!handle || !active) return;
        if (active.stepping) { success = true; return; }
        active.stepping = YES;
        NSOpenGLContext *previous = NSOpenGLContext.currentContext;
        if (activate_context) activate_context();
        NSArray *input = [active.input copy];
        [active.input removeAllObjects];
        NSString *script = [NSString stringWithFormat:@"__import__('embedded').input_events(__import__('json').loads(%@[0]));__import__('embedded').step()", Literal(@[Literal(input)])];
        success = python_run(script.UTF8String) == 0;
        if (previous) [previous makeCurrentContext]; else [NSOpenGLContext clearCurrentContext];
        active.stepping = NO;
    });
    return success;
}
extern "C" void aether_renpy_native_input(void *handle, const char *event) {
    NSString *json = @(event);
    OnUI(^{
        if (!handle || !active) return;
        id value = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if (![value isKindOfClass:NSDictionary.class]) return;
        if (active.input.count < 256) [active.input addObject:value];
    });
}
extern "C" void aether_renpy_native_close(void *handle) {
    if (!handle) return;
    AetherRenpyNativeHost *host = (__bridge_transfer AetherRenpyNativeHost *)handle;
    OnUI(^{
        NSOpenGLContext *previous = NSOpenGLContext.currentContext;
        if (activate_context) activate_context();
        python_run("__import__('embedded').close_session()");
        if (previous) [previous makeCurrentContext]; else [NSOpenGLContext clearCurrentContext];
        [host.view removeFromSuperview]; [host.parent removeFromSuperview];
        [host.window makeFirstResponder:host.previousResponder]; active = nil;
    });
}
extern "C" void aether_renpy_native_pause(void *handle, bool paused) {
    OnUI(^{ if (handle && active) python_run(paused ? "__import__('embedded').pause(True)" : "__import__('embedded').pause(False)"); });
}
extern "C" bool aether_renpy_native_is_embedded(void *handle) {
    __block bool result = false;
    AetherRenpyNativeHost *host = (__bridge AetherRenpyNativeHost *)handle;
    OnUI(^{ result = host.view != nil && host.view.window == host.window; });
    return result;
}
extern "C" void aether_renpy_native_rect(void *handle, double x, double y, double width, double height) {
    AetherRenpyNativeHost *host = (__bridge AetherRenpyNativeHost *)handle;
    OnUI(^{
        NSView *parent = host.parent.superview;
        if (!parent) return;
        NSRect bounds = parent.bounds;
        NSRect rect = NSMakeRect(x * bounds.size.width, y * bounds.size.height, width * bounds.size.width, height * bounds.size.height);
        if (!parent.isFlipped) rect.origin.y = bounds.size.height - rect.origin.y - rect.size.height;
        host.parent.frame = rect;
        if (set_bounds) set_bounds(rect.size.width, rect.size.height);
    });
}
