#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <TargetConditionals.h>
#include <stdlib.h>
#include <string.h>
#include <sys/clonefile.h>
#include "../../unity_runtime/apple_import_cache.h"
#include <unistd.h>
#if TARGET_OS_IPHONE
#import <AVFAudio/AVFAudio.h>
#import <QuartzCore/QuartzCore.h>
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#include <mutex>
#include <strings.h>
#include <string>
#include <vector>
#import <mach-o/ldsyms.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include "../../unity_runtime/ios_scene_keyboard.h"
#include "../../unity_runtime/ios_imported_saves.h"
#include "../../unity_runtime/viewport.h"
#else
#import <AppKit/AppKit.h>
#endif
#include <godot_cpp/classes/image.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include "../../unity_runtime/packed_data.h"
#include "../../unity_runtime/legacy_settings.h"
#include "../../unity_runtime/legacy_plugin_exports.h"

static NSFileManager *Files() { return NSFileManager.defaultManager; }
static NSString *Child(NSString *base, NSString *child) { return [base stringByAppendingPathComponent:child]; }
static BOOL Exists(NSString *path) { return [Files() fileExistsAtPath:path]; }
static NSString *Resources() { return Child(NSBundle.mainBundle.resourcePath, @"aether-unity"); }

// Effekseer passes version-specific structures across P/Invoke. Use the
// matching native package only for the official 1.60b x86 and x64 plug-ins.
static bool IsEffekseer160b(NSString *name, NSData *bytes) {
    if ([name caseInsensitiveCompare:@"EffekseerUnity.dll"] != NSOrderedSame || bytes.length > UINT32_MAX)
        return false;
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, hash);
    NSMutableString *digest = [NSMutableString stringWithCapacity:64];
    for (unsigned char value : hash) [digest appendFormat:@"%02x", value];
    return [digest isEqual:@"54efa0af01bfc394d4c607576c02464e89b6ba15efa17cd6b440ac91b21f017b"] ||
           [digest isEqual:@"9b901f6024a613fe1fab9f350b0150642de4f7fda046ec8224739714010320d4"];
}

static BOOL CopyImport(NSString *source, NSString *destination, NSError **error) {
    if (clonefile(source.fileSystemRepresentation, destination.fileSystemRepresentation, CLONE_NOFOLLOW) == 0) return YES;
    return [Files() copyItemAtPath:source toPath:destination error:error];
}

// NSDirectoryEnumerator yields canonicalized URLs (for example /private/var/... for /var/...).
// Resolve the root identically before stripping its prefix so relative paths stay aligned.
static NSURL *CanonicalDirectoryURL(NSString *path, NSError **error) {
    char *resolved = realpath(path.fileSystemRepresentation, nullptr);
    if (!resolved) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        return nil;
    }
    NSString *canonical = [Files() stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
    free(resolved);
    return [NSURL fileURLWithPath:canonical isDirectory:YES];
}

static NSString *RelativeEntryPath(NSURL *url, NSString *prefix, NSError **error) {
    NSString *path = url.path;
    if ([path hasPrefix:prefix]) return [path substringFromIndex:prefix.length];
    NSString *normalizedPath = path.precomposedStringWithCanonicalMapping;
    NSString *normalizedPrefix = prefix.precomposedStringWithCanonicalMapping;
    if ([normalizedPath hasPrefix:normalizedPrefix])
        return [normalizedPath substringFromIndex:normalizedPrefix.length];
    if (error) {
        *error = [NSError errorWithDomain:@"AetherUnity" code:2 userInfo:@{NSLocalizedDescriptionKey:
            [NSString stringWithFormat:@"Enumerated Unity path escaped its root: %@", url.lastPathComponent]}];
    }
    return nil;
}

// Some desktop builds put the scenes and built-in resources inside data.unity3d
// while leaving Managed, StreamingAssets and external stream files beside it.
static NSString *PreparePacked(NSString *source, NSString *loose, aether::unity::ConvertStream convert) {
    try {
        aether::unity::UnpackPlayerData(Child(source, @"data.unity3d").fileSystemRepresentation, loose.fileSystemRepresentation, convert);
    } catch (const std::exception &error) {
        return [NSString stringWithUTF8String:error.what()];
    }
    __block NSError *failure = nil;
    NSURL *root = CanonicalDirectoryURL(source, &failure);
    if (!root) return failure.localizedDescription;
    NSString *prefix = [root.path hasSuffix:@"/"] ? root.path : [root.path stringByAppendingString:@"/"];
    NSDirectoryEnumerator *entries = [Files() enumeratorAtURL:root includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:0 errorHandler:^BOOL(NSURL *url, NSError *error) { failure = error; return NO; }];
    for (NSURL *url in entries) {
        NSString *relative = RelativeEntryPath(url, prefix, &failure);
        if (!relative) break;
        if ([relative isEqualToString:@"data.unity3d"]) continue;
        NSString *target = Child(loose, relative);
        BOOL directory = NO;
        if ([Files() fileExistsAtPath:target isDirectory:&directory]) {
            NSNumber *sourceDirectory = nil;
            if (![url getResourceValue:&sourceDirectory forKey:NSURLIsDirectoryKey error:&failure]) break;
            if (sourceDirectory.boolValue != directory) return @"A UnityFS member conflicts with a loose game directory.";
            continue;
        }
        if (!CopyImport(url.path, target, &failure)) break;
        [entries skipDescendants];
    }
    return failure.localizedDescription;
}

#include "../../unity_runtime/legacy_portable_saves.inc"

static NSArray<NSString *> *DesktopSidecars(NSString *data) {
    NSString *parent = data.stringByDeletingLastPathComponent;
    NSString *archive = Child(parent, @"CatSystem");
    if (!Exists(Child(data, @"Managed/CatSystem.File.dll")) || !Exists(archive)) return @[];
    NSString *name = data.lastPathComponent;
    NSMutableArray *paths = [NSMutableArray arrayWithObject:archive];
    if ([name.lowercaseString hasSuffix:@"_data"]) {
        NSString *exe = [[name substringToIndex:name.length-5] stringByAppendingString:@".exe"];
        for (NSString *entry in [Files() contentsOfDirectoryAtPath:parent error:nil]) {
            if ([entry caseInsensitiveCompare:exe] == NSOrderedSame) {
                [paths addObject:Child(parent,entry)];
                break;
            }
        }
    }
    return paths;
}

static NSString *PrepareCatSystemConfig(NSString *config, NSString *data) {
    NSString *destination = config;
    NSString *metadata = [NSString stringWithContentsOfFile:Child(data, @"app.info")
        encoding:NSUTF8StringEncoding error:nil];
    NSArray<NSString *> *lines = [metadata componentsSeparatedByString:@"\n"];
    if (lines.count >= 2) {
        NSMutableCharacterSet *invalid = NSCharacterSet.controlCharacterSet.mutableCopy;
        [invalid addCharactersInString:@"/\\:"];
        for (NSUInteger i = 0; i < 2; ++i) {
            NSString *name = [lines[i] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
            if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."] ||
                [name rangeOfCharacterFromSet:invalid].location != NSNotFound) {
                destination = config;
                break;
            }
            destination = Child(destination, name);
        }
    }
    NSError *error = nil;
    [Files() createDirectoryAtPath:destination withIntermediateDirectories:YES attributes:nil error:&error];
    return error.localizedDescription;
}

#if !TARGET_OS_IPHONE
#include "../../unity_runtime/legacy_mac_import.inc"

static NSString *Helpers() { return Child(NSBundle.mainBundle.bundlePath, @"Contents/Helpers/AetherUnity"); }

static NSString *Run(NSString *executable, NSArray<NSString *> *args) {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:executable];
    task.arguments = args;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) return error.localizedDescription;
    [task waitUntilExit];
    return task.terminationStatus == 0 ? nil : [NSString stringWithFormat:@"%@ exited with code %d.", executable.lastPathComponent, task.terminationStatus];
}
#endif

// Identity includes loose scenes, streamed bundles and managed assemblies. Checking just
// globalgamemanagers would silently reuse obsolete data after a translation or patch.
static NSString *ImportKey(NSString *source, NSString *packID, NSArray<NSString *> *sidecars, NSError **failure) {
    NSArray *keys = @[NSURLIsRegularFileKey, NSURLIsDirectoryKey, NSURLFileSizeKey, NSURLContentModificationDateKey, NSURLIsSymbolicLinkKey];
    NSMutableArray<NSString *> *records = [NSMutableArray arrayWithObject:packID];
    BOOL (^record)(NSURL *, NSString *, NSError **) = ^BOOL(NSURL *url, NSString *relative, NSError **error) {
        NSDictionary *attributes = [url resourceValuesForKeys:keys error:error];
        if (!attributes) return NO;
        if ([attributes[NSURLIsSymbolicLinkKey] boolValue]) {
            *error = [NSError errorWithDomain:@"AetherUnity" code:1 userInfo:@{NSLocalizedDescriptionKey:
                [NSString stringWithFormat:@"Unity data contains a symbolic link: %@", url.lastPathComponent]}];
            return NO;
        }
        if ([attributes[NSURLIsRegularFileKey] boolValue]) {
            [records addObject:[NSString stringWithFormat:@"%lu:%@:%@:%a", (unsigned long)relative.length, relative,
                attributes[NSURLFileSizeKey], [attributes[NSURLContentModificationDateKey] timeIntervalSinceReferenceDate]]];
        }
        return YES;
    };
    for (NSString *path in [@[source] arrayByAddingObjectsFromArray:sidecars]) {
        NSURL *base = [NSURL fileURLWithPath:path];
        BOOL sidecar = ![path isEqualToString:source];
        NSString *prefix = sidecar ? Child(@"..",path.lastPathComponent) : @"";
        if (sidecar && !record(base,prefix,failure)) return nil;
        NSNumber *directory = nil;
        if (![base getResourceValue:&directory forKey:NSURLIsDirectoryKey error:failure]) return nil;
        if (!directory.boolValue) continue;
        NSURL *root = CanonicalDirectoryURL(path, failure);
        if (!root) return nil;
        NSString *rootPrefix = [root.path hasSuffix:@"/"] ? root.path : [root.path stringByAppendingString:@"/"];
        __block NSError *scanError = nil;
        NSDirectoryEnumerator *entries = [Files() enumeratorAtURL:root includingPropertiesForKeys:keys options:0
            errorHandler:^BOOL(NSURL *url, NSError *error) { scanError = error; return NO; }];
        for (NSURL *url in entries) {
            NSString *relative = RelativeEntryPath(url, rootPrefix, failure);
            if (!relative || !record(url, sidecar ? Child(prefix,relative) : relative,failure)) return nil;
        }
        if (scanError) { *failure = scanError; return nil; }
    }
    [records sortUsingSelector:@selector(compare:)];
    NSData *bytes = [NSPropertyListSerialization dataWithPropertyList:records format:NSPropertyListBinaryFormat_v1_0 options:0 error:failure];
    if (!bytes) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
    NSMutableString *key = [NSMutableString stringWithString:@"import-"];
    for (unsigned char value : digest) [key appendFormat:@"%02x", value];
    return key;
}

#if TARGET_OS_IPHONE
static BOOL ShouldPreserveDesktopMovieModule(NSString *version, NSString *module, NSString *destination) {
    if (!([version hasPrefix:@"2017."] || [version hasPrefix:@"2018."])) return NO;
    if (!([module isEqualToString:@"UnityEngine.AudioModule.dll"] ||
          [module isEqualToString:@"UnityEngine.UnityWebRequestAudioModule.dll"] ||
          [module isEqualToString:@"UnityEngine.UnityWebRequestWWWModule.dll"])) return NO;
    if (!Exists(destination)) return NO;
    NSData *bytes = [NSData dataWithContentsOfFile:destination];
    if (!bytes.length) return NO;
    static NSData *marker;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ marker = [@"MovieTexture" dataUsingEncoding:NSASCIIStringEncoding]; });
    return [bytes rangeOfData:marker options:0 range:NSMakeRange(0, bytes.length)].location != NSNotFound;
}
#endif

static NSString *PrepareLegacyData(NSString *source, BOOL move, NSString *temporary, NSString *version, NSString *profile, BOOL il2cpp = NO) {
    NSError *error = nil;
    NSString *data = Child(temporary, @"Data");
    if (![Files() createDirectoryAtPath:temporary withIntermediateDirectories:YES attributes:nil error:&error] ||
        !(move ? [Files() moveItemAtPath:source toPath:data error:&error]
               : CopyImport(source, data, &error))) return error.localizedDescription;
    // The importer compares the game's font fields with the installed SDK.
    NSString *font = Child(data, @"Managed/UnityEngine.TextCoreFontEngineModule.dll");
    if (!il2cpp && [version isEqual:@"2021.3.45f1"] && Exists(font) &&
        ![Files() moveItemAtPath:font toPath:Child(temporary, @"textcore-source") error:&error])
        return error.localizedDescription;
#if TARGET_OS_IPHONE
    // Unity 6 moved its device shaders from Data to Data/Resources.
    NSString *kit = Child(Child(Resources(), @"legacy"), version);
    NSString *defaults = @"unity default resources";
    NSString *resources = [version hasPrefix:@"6000."] ? Child(data, @"Resources") : data;
    if (![Files() createDirectoryAtPath:resources withIntermediateDirectories:YES attributes:nil error:&error])
        return error.localizedDescription;
    NSString *target = Child(resources, defaults);
    if (Exists(target) && ![Files() removeItemAtPath:target error:&error]) return error.localizedDescription;
    if (!CopyImport(Child(kit, defaults), target, &error)) return error.localizedDescription;
    if (il2cpp) {
        // The device player looks under Managed before the script VM opens
        // the original Windows files. Clone only metadata and runtime tables.
        for (NSString *folder in @[@"Metadata", @"Resources"]) {
            NSString *origin = Child(Child(data, @"il2cpp_data"), folder);
            if ([folder isEqual:@"Resources"] && !Exists(origin)) continue;
            NSString *destination = Child(Child(data, @"Managed"), folder);
            if (![Files() createDirectoryAtPath:destination withIntermediateDirectories:YES attributes:nil error:&error])
                return error.localizedDescription;
            NSArray<NSString *> *files = [folder isEqual:@"Metadata"] ? @[@"global-metadata.dat"]
                : [Files() contentsOfDirectoryAtPath:origin error:&error];
            if (!files) return error.localizedDescription;
            for (NSString *file in files) {
                if (![file hasSuffix:@".dat"]) continue;
                NSString *out = Child(destination, file);
                if (Exists(out) && ![Files() removeItemAtPath:out error:&error]) return error.localizedDescription;
                if (!CopyImport(Child(origin, file), out, &error)) return error.localizedDescription;
            }
        }
    } else {
        // Windows builds omit mobile callbacks. Retain MovieTexture fields on
        // 2017/2018 when replacing the remaining modules with the iOS SDK.
        NSString *engine = Child(kit, @"Managed");
        NSArray<NSString *> *modules = [Files() contentsOfDirectoryAtPath:engine error:&error];
        if (!modules) return error.localizedDescription;
        for (NSString *module in modules) {
            NSString *destination = Child(Child(data, @"Managed"), module);
            if (ShouldPreserveDesktopMovieModule(version, module, destination)) continue;
            if (Exists(destination) && ![Files() removeItemAtPath:destination error:&error]) return error.localizedDescription;
            if (!CopyImport(Child(engine, module), destination, &error)) return error.localizedDescription;
        }
    }
    // Modern format-22 profiles convert BuildSettings together with their shaders in EmuImportLegacyMetal.
    if (profile.length || (il2cpp && ![version isEqual:@"2018.2.19f1"])) return nil;
#else
    if ([version isEqual:@"2017.4.8f1"]) return nil; // Format-17 conversion in emuimport.
    if (profile.length) {
        NSString *engine = Child(Child(Resources(), @"managed"), profile);
        NSArray<NSString *> *modules = [Files() contentsOfDirectoryAtPath:engine error:&error];
        if (!modules) return error.localizedDescription;
        for (NSString *module in modules) {
            NSString *destination = Child(Child(data, @"Managed"), module);
            if (Exists(destination) && ![Files() removeItemAtPath:destination error:&error]) return error.localizedDescription;
            if (!CopyImport(Child(engine, module), destination, &error)) return error.localizedDescription;
        }
        // The importer has a release-specific BuildSettings layout for these Mac profiles.
        // emuimport converts it together with the shaders after installing these assemblies.
        return nil;
    }
#endif
    try {
        aether::unity::SelectLegacyRenderer(Child(data, @"globalgamemanagers").fileSystemRepresentation,
                                           version.UTF8String, aether::unity::LegacyRenderer::Metal);
    } catch (const std::exception &e) { return [NSString stringWithUTF8String:e.what()]; }
    return nil;
}

@interface AetherUnitySession : NSObject
@property(nonatomic,copy) NSString *state;
@property(nonatomic,copy) NSString *failure;
@property(nonatomic,copy) NSString *saves;
@property(nonatomic,copy) NSString *legacySource;
@property(atomic) BOOL cancelled;
#if TARGET_OS_IPHONE
@property(nonatomic,copy) NSString *legacyFramework;
@property(nonatomic,copy) NSString *scriptVersion;
@property(nonatomic) BOOL sharedScripting;
@property(nonatomic,copy) NSString *source;
@property(nonatomic,copy) AVAudioSessionCategory libraryAudioCategory;
@property(nonatomic,copy) AVAudioSessionMode libraryAudioMode;
@property(nonatomic) AVAudioSessionCategoryOptions libraryAudioOptions;
@property(nonatomic) AVAudioSessionRouteSharingPolicy libraryAudioPolicy;
- (void)activateGameAudio;
#else
@property(nonatomic,strong) NSTask *player;
@property(nonatomic,copy) NSString *scriptData;
@property(nonatomic,copy) NSString *scriptPlayer;
@property(nonatomic,copy) NSString *scriptError;
@property(nonatomic,copy) NSString *scriptReady;
#endif
- (void)start:(NSString *)source version:(NSString *)version cache:(NSString *)cache saves:(NSString *)saves;
- (void)play:(NSString *)directory;
- (void)close;
@end

#if TARGET_OS_IPHONE
@protocol AUController <NSObject>
- (UIWindow *)window;
- (void)applicationDidBecomeActive:(UIApplication *)app;
- (void)applicationWillResignActive:(UIApplication *)app;
- (void)applicationDidEnterBackground:(UIApplication *)app;
- (void)applicationWillEnterForeground:(UIApplication *)app;
- (void)applicationDidReceiveMemoryWarning:(UIApplication *)app;
@end
@protocol AURuntime <NSObject>
+ (id<AURuntime>)getInstance;
- (id<AUController>)appController;
- (void)setExecuteHeader:(const void *)header;
- (void)runEmbeddedWithArgc:(int)argc argv:(char **)argv appLaunchOpts:(NSDictionary *)options;
- (void)showUnityWindow;
- (void)pause:(BOOL)pause;
@optional
- (void)setHostWindow:(UIWindow *)window;
@end
// Both the Mono interpreter and HybridCLR retain the game's assemblies when
// paused. A matching SDK alone does not make a different import resumable.
static id<AURuntime> runtime;
static NSString *loadedImport;
static NSString *loadedSource;
static NSString *loadedSaves;
static NSString *savedWorkingDirectory;
static UIWindow *libraryWindow;
static BOOL unityLocksLandscape = YES;
static AetherUnitySession *visibleSession;
static UIButton *returnButton;
static NSLayoutConstraint *returnButtonWidthConstraint;
static NSLayoutConstraint *returnButtonHeightConstraint;
static BOOL returnButtonExpanded = NO;
static dispatch_block_t returnButtonHideWork;

struct UnityOverlayTouch {
    int index;
    int phase; // 0=began, 1=moved, 2=ended, 3=cancelled
    double x;
    double y;
};
static std::mutex overlayTouchMutex;
static std::vector<UnityOverlayTouch> overlayTouches;

@interface AetherUnityControlsOverlay : UIView
@property(nonatomic, strong) NSArray<NSArray<NSNumber *> *> *regions;
@property(nonatomic, strong) NSMutableArray *touchSlots;
- (BOOL)containsControl:(CGPoint)point;
- (void)clearTouches;
@end

@implementation AetherUnityControlsOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.clearColor;
        self.opaque = NO;
        self.multipleTouchEnabled = YES;
        self.layer.contentsGravity = kCAGravityResize;
        self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        self.hidden = YES;
        self.touchSlots = [NSMutableArray array];
    }
    return self;
}
- (BOOL)containsControl:(CGPoint)point {
    if (self.hidden || self.bounds.size.width <= 0 || self.bounds.size.height <= 0) return NO;
    const double x = point.x / self.bounds.size.width, y = point.y / self.bounds.size.height;
    for (NSArray<NSNumber *> *r in self.regions) {
        if (r.count == 4 && x >= r[0].doubleValue && y >= r[1].doubleValue &&
            x < r[0].doubleValue + r[2].doubleValue && y < r[1].doubleValue + r[3].doubleValue) return YES;
    }
    return NO;
}
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    return [self containsControl:point] ? self : nil;
}
- (int)slotForTouch:(UITouch *)touch allocate:(BOOL)allocate {
    for (NSUInteger i = 0; i < self.touchSlots.count; ++i) {
        if (self.touchSlots[i] == touch) return (int)i;
    }
    if (!allocate) return -1;
    for (NSUInteger i = 0; i < self.touchSlots.count; ++i) {
        if (self.touchSlots[i] == NSNull.null) {
            self.touchSlots[i] = touch;
            return (int)i;
        }
    }
    if (self.touchSlots.count >= 10) return -1;
    int slot = (int)self.touchSlots.count;
    [self.touchSlots addObject:touch];
    return slot;
}
- (void)enqueueTouches:(NSSet<UITouch *> *)touches phase:(int)phase {
    const CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) return;
    std::lock_guard<std::mutex> lock(overlayTouchMutex);
    for (UITouch *touch in touches) {
        int slot = [self slotForTouch:touch allocate:(phase == 0)];
        if (slot < 0) continue;
        CGPoint p = [touch locationInView:self];
        overlayTouches.push_back({slot, phase, p.x / size.width, p.y / size.height});
        if (phase == 2 || phase == 3) self.touchSlots[(NSUInteger)slot] = NSNull.null;
    }
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self enqueueTouches:touches phase:0]; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self enqueueTouches:touches phase:1]; }
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self enqueueTouches:touches phase:2]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self enqueueTouches:touches phase:3]; }
- (void)clearTouches {
    [self.touchSlots removeAllObjects];
    std::lock_guard<std::mutex> lock(overlayTouchMutex);
    overlayTouches.clear();
}
@end

static AetherUnityControlsOverlay *controlsOverlay;

static void (*unityInjectKey)(int, int);
static void (*unityInjectMouseButton)(int, int);
static void (*unityInjectMousePosition)(float, float, int);
static void (*unityInjectScroll)(float);
static void (*unityClearInjectedInput)(void);
static void (*unitySetViewportSize)(int, int);

static void OnUnityApplicationQuit(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (visibleSession) [visibleSession close];
    });
}

static void EnsureOverlayOrdering(UIWindow *window) {
    if (!window || !visibleSession) return;
    if (controlsOverlay) {
        if (!CGRectEqualToRect(controlsOverlay.frame, window.bounds)) {
            controlsOverlay.frame = window.bounds;
        }
        controlsOverlay.layer.zPosition = 10000.0;
        if (controlsOverlay.superview != window) {
            [window addSubview:controlsOverlay];
        }
    }
    if (returnButton) {
        returnButton.layer.zPosition = 10001.0;
        if (returnButton.superview != window) {
            [window addSubview:returnButton];
        }
    }
    NSArray<UIView *> *subs = window.subviews;
    NSUInteger count = subs.count;
    BOOL ordered = NO;
    if (controlsOverlay && returnButton && count >= 2) {
        ordered = (subs[count - 2] == controlsOverlay && subs[count - 1] == returnButton);
    } else if (returnButton && !controlsOverlay && count >= 1) {
        ordered = (subs[count - 1] == returnButton);
    } else if (controlsOverlay && !returnButton && count >= 1) {
        ordered = (subs[count - 1] == controlsOverlay);
    }
    if (!ordered) {
        if (controlsOverlay) [window bringSubviewToFront:controlsOverlay];
        if (returnButton) [window bringSubviewToFront:returnButton];
    }
}

static void CancelReturnButtonAutoHide(void) {
    if (returnButtonHideWork) {
        dispatch_block_cancel(returnButtonHideWork);
        returnButtonHideWork = nil;
    }
}

static void SetReturnButtonExpanded(BOOL expanded, BOOL animated) {
    if (!returnButton) return;
    returnButtonExpanded = expanded;
    CancelReturnButtonAutoHide();
    void (^apply)(void) = ^{
        if (!returnButton) return;
        [returnButton setTitle:(expanded ? @"‹ Aether" : @"‹") forState:UIControlStateNormal];
        returnButton.alpha = expanded ? 0.85 : 0.18;
        returnButtonWidthConstraint.constant = expanded ? 82.0 : 28.0;
        returnButtonHeightConstraint.constant = expanded ? 38.0 : 32.0;
        [returnButton.superview layoutIfNeeded];
    };
    if (animated) [UIView animateWithDuration:0.25 animations:apply];
    else apply();
    if (expanded) {
        __weak UIButton *weakButton = returnButton;
        returnButtonHideWork = dispatch_block_create((dispatch_block_flags_t)0, ^{
            if (weakButton && weakButton == returnButton && returnButtonExpanded) {
                SetReturnButtonExpanded(NO, YES);
            }
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), returnButtonHideWork);
    }
}

// IL2CPP asks its host for an on-device library name before resolving P/Invokes.
static std::string offlineSteamPath;
static const char *ResolveUnityPlugin(const char *name) {
    if (!name) return name;
    for (const char *alias : {"steam_api", "steam_api.dll", "steam_api64", "steam_api64.dll", "libsteam_api"}) {
        if (strcasecmp(name, alias) == 0) return offlineSteamPath.c_str();
    }
    return name;
}
static bool InstallUnityPluginResolver(NSBundle *engine) {
    NSString *path = Child(NSBundle.mainBundle.privateFrameworksPath, @"AetherUnitySteam.framework/AetherUnitySteam");
    if (!Exists(path)) return false;
    void *handle = dlopen(engine.executablePath.fileSystemRepresentation, RTLD_LAZY | RTLD_NOLOAD);
    if (!handle) return false;
    using Setter = void (*)(const char *(*)(const char *));
    auto setResolver = reinterpret_cast<Setter>(dlsym(handle, "il2cpp_set_find_plugin_callback"));
    if (setResolver) {
        offlineSteamPath = path.fileSystemRepresentation;
        setResolver(ResolveUnityPlugin);
    }
    dlclose(handle);
    return setResolver != nullptr;
}

static NSString *ScriptingPath(NSString *name) {
    return Child(Child(NSBundle.mainBundle.privateFrameworksPath, [name stringByAppendingString:@".framework"]), name);
}

static void BindUnityControls(void *handle) {
    unityInjectKey = reinterpret_cast<void (*)(int, int)>(dlsym(handle, "AetherUnityInjectKey"));
    unityInjectMouseButton = reinterpret_cast<void (*)(int, int)>(dlsym(handle, "AetherUnityInjectMouseButton"));
    unityInjectMousePosition = reinterpret_cast<void (*)(float, float, int)>(dlsym(handle, "AetherUnityInjectMousePosition"));
    unityInjectScroll = reinterpret_cast<void (*)(float)>(dlsym(handle, "AetherUnityInjectScroll"));
    unityClearInjectedInput = reinterpret_cast<void (*)(void)>(dlsym(handle, "AetherUnityClearInjectedInput"));
    unitySetViewportSize = reinterpret_cast<void (*)(int, int)>(dlsym(handle, "AetherUnitySetViewportSize"));
}

static NSString *BindScripting(AetherUnitySession *session, NSString *directory) {
    BOOL native = session.scriptVersion.length > 0;
    if (!native && !session.sharedScripting) return nil;
    NSString *vm = ScriptingPath(native ? @"AetherUnityIL2CPP" : @"AetherUnityManaged");
    void *handle = dlopen(vm.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
    if (!handle) return @"The selected Unity scripting framework could not be loaded.";
    if (native) {
        using Configure = int (*)(const char *);
        auto configure = reinterpret_cast<Configure>(dlsym(handle, "AetherUnityConfigureIL2CPP"));
        if (!configure || !configure(session.source.fileSystemRepresentation))
            return @"The Unity IL2CPP interpreter could not be configured.";
        BindUnityControls(handle);
        setenv("AETHER_UNITY_IL2CPP_DATA", session.source.fileSystemRepresentation, 1);
        setenv("AETHER_UNITY_IL2CPP_OVERLAY", Child(directory, @"Data").fileSystemRepresentation, 1);
        setenv("AETHER_UNITY_IL2CPP_SDK", session.scriptVersion.UTF8String, 1);
        setenv("AETHER_UNITY_IL2CPP_ERROR_FILE", Child(directory, @"script.error").fileSystemRepresentation, 1);
        setenv("EMU_APPLE_SAVE_ROOT", session.saves.fileSystemRepresentation, 1);
    }
    if (session.sharedScripting) {
        void *bridge = dlopen(ScriptingPath(@"AetherUnityScripting").fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
        using Bind = const char *(*)(void *);
        auto bind = bridge ? reinterpret_cast<Bind>(dlsym(bridge, "AetherUnityBindScripting")) : nullptr;
        if (!bind) return @"The Unity scripting bridge could not be loaded.";
        if (const char *missing = bind(handle))
            return [NSString stringWithFormat:@"Missing Unity scripting binding: %s", missing];
    }
    return nil;
}

static NSString *ConfigureLegacyInterpreter(NSString *directory) {
    NSString *frameworks = NSBundle.mainBundle.privateFrameworksPath;
    NSString *vm = Child(frameworks, @"AetherUnityManaged.framework/AetherUnityManaged");
    void *handle = dlopen(vm.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
    if (!handle) return @"The legacy Unity scripting framework did not load.";
    using Configure = int (*)(const char *, const char *);
    using Map = void (*)(const char *, const char *);
    auto configure = reinterpret_cast<Configure>(dlsym(handle, "AetherUnityConfigureLegacyMono"));
    auto map = reinterpret_cast<Map>(dlsym(handle, "AetherUnityMapLegacyPlugin"));
    NSString *data = Child(directory, @"Data");
    NSString *profile = Child(Resources(), @"Data/EmuAOT");
    NSString *compat = Child(frameworks, @"AetherUnityCompatibility.framework/AetherUnityCompatibility");
    NSString *steam = Child(frameworks, @"AetherUnitySteam.framework/AetherUnitySteam");
    NSString *failure = nil;
    if (!map || !configure || !Exists(steam) || !Exists(compat) ||
        !configure(profile.fileSystemRepresentation, Child(data, @"Managed").fileSystemRepresentation)) {
        failure = @"The legacy Unity scripting libraries or imported assemblies are missing.";
    } else {
        for (const char *alias : {"System.Native", "System.Net.Security.Native", "System.IO.Compression.Native", "mono-native", "libmono-native"})
            map(alias, vm.fileSystemRepresentation);
        for (const char *alias : {"steam_api", "steam_api.dll", "steam_api64", "steam_api64.dll", "libsteam_api"})
            map(alias, steam.fileSystemRepresentation);
        for (const char *alias : {"user32", "user32.dll", "kernel32", "kernel32.dll", "gdiplus", "gdiplus.dll", "libgdiplus",
                                  "MonoPosixHelper", "libMonoPosixHelper", "libMonoPosixHelper.dylib",
                                  "libwebp", "libwebp.dll", "libwebpdecoder", "libwebpdecoder.dll", "libwebpdemux", "libwebpdemux.dll"})
            map(alias, compat.fileSystemRepresentation);
        NSString *cubism = Child(frameworks, @"AetherUnityCubism.framework/AetherUnityCubism");
        if (Exists(cubism)) {
            for (const char *alias : {"Live2DCubismCore", "Live2DCubismCore.dll", "libLive2DCubismCore"})
                map(alias, cubism.fileSystemRepresentation);
        }
        map("libc", "/usr/lib/libSystem.B.dylib");
        NSString *plugins = Child(data, @"Plugins");
        for (NSString *relative in [Files() enumeratorAtPath:plugins]) {
            if ([relative.pathExtension caseInsensitiveCompare:@"dll"] != NSOrderedSame) continue;
            NSError *error = nil;
            NSData *bytes = [NSData dataWithContentsOfFile:Child(plugins, relative) options:NSDataReadingMappedIfSafe error:&error];
            if (!bytes) { failure = error.localizedDescription; break; }
            if (IsEffekseer160b(relative.lastPathComponent, bytes)) {
                NSString *plugin = Child(frameworks, @"AetherUnityEffekseer.framework/AetherUnityEffekseer");
                if (!Exists(plugin)) { failure = @"The Effekseer Unity plug-in is missing."; break; }
                map("EffekseerUnity", plugin.fileSystemRepresentation);
                map("EffekseerUnity.dll", plugin.fileSystemRepresentation);
            } else if (aether::unity::HasMediaAdapterABI({static_cast<const char *>(bytes.bytes), bytes.length})) {
                NSString *file = relative.lastPathComponent;
                map(file.UTF8String, compat.fileSystemRepresentation);
                map(file.stringByDeletingPathExtension.UTF8String, compat.fileSystemRepresentation);
            }
        }
        using SetQuit = void (*)(void (*)(void));
        auto setQuit = reinterpret_cast<SetQuit>(dlsym(handle, "AetherUnitySetQuitCallback"));
        if (setQuit) setQuit(OnUnityApplicationQuit);
        // The player links both frameworks. Use the UIKit observer to validate
        // Unity's simulated mouse buttons when it batches several taps.
        using ChordSize = int (*)(void);
        using SetChordSource = void (*)(ChordSize);
        auto setChordSource = reinterpret_cast<SetChordSource>(dlsym(handle, "AetherUnitySetTouchChordSource"));
        if (setChordSource) {
            void *windowAPI = dlopen(compat.fileSystemRepresentation, RTLD_NOW | RTLD_NOLOAD);
            if (windowAPI) {
                setChordSource(reinterpret_cast<ChordSize>(dlsym(windowAPI, "AetherUnityTouchChordSize")));
                dlclose(windowAPI);
            }
        }
        BindUnityControls(handle);
    }
    dlclose(handle);
    return failure;
}

// UIKit sizes the controller's root view to the whole window. Keep the real
// UnityView as a child, so Unity reports the fitted drawable size to scripts
// and UIKit delivers touches in exactly that same coordinate system.
@interface AetherUnityViewport : UIView
@property(nonatomic, strong) UIView *game;
@property(nonatomic) CGFloat aspect;
@property(nonatomic) CGFloat drawableScale;
@property(nonatomic) BOOL fullHD;
@end

@implementation AetherUnityViewport
- (void)willRemoveSubview:(UIView *)subview {
    [super willRemoveSubview:subview];
    // UIKit defers layout until after the move. Never enqueue a block
    // capturing this viewport: Unity also removes views during teardown.
    if (subview == _game && self.superview) [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    UIView *game = self.game;
    if (game.superview != self) {
        // The opaque viewport otherwise covers the drawable. Only reclaim a
        // direct child of this window, never a replacement controller's view.
        UIWindow *window = self.window;
        if (!window || window.rootViewController.viewIfLoaded != self || game.superview != window) return;
        [self addSubview:game];
    }
    // Unity 2018 creates its first render surface before presenting the
    // controller. A detached viewport has no insets or screen scale yet.
    UIWindow *host = self.window ?: libraryWindow;
    CGRect area = UIEdgeInsetsInsetRect(self.bounds, self.window ? self.safeAreaInsets : host.safeAreaInsets);
    if (CGRectIsEmpty(area)) return;
    const aether::unity::Viewport available{area.origin.x, area.origin.y, area.size.width, area.size.height};
    const CGRect bounds = self.bounds;
    const aether::unity::Viewport window{bounds.origin.x, bounds.origin.y, bounds.size.width, bounds.size.height};
    const CGFloat scale = host.screen.scale ?: self.contentScaleFactor;
    const bool phone = host.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPhone;
    const auto fit = window.fitGame(available, self.aspect, scale, phone);
    CGRect frame = CGRectMake(fit.x, fit.y, fit.width, fit.height);
    // Unity caches the backbuffer size when it receives the fitted frame.
    // Changing scale afterwards can leave it using the pre-rotation bounds.
    const CGFloat drawableScale = fit.drawableScale(scale, phone, self.fullHD);
    const bool restore = self.drawableScale > 0;
    self.drawableScale = drawableScale < scale ? drawableScale : 0;
    if ((self.drawableScale > 0 || restore) && std::abs(game.contentScaleFactor - drawableScale) > 1e-6)
        game.contentScaleFactor = drawableScale;
    if (!CGRectEqualToRect(game.frame, frame)) game.frame = frame;
    if (unitySetViewportSize) unitySetViewportSize(std::lround(fit.width * drawableScale),
                                                   std::lround(fit.height * drawableScale));
}
- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self setNeedsLayout];
}
@end

static void FitLegacyUnityView(CGFloat aspect, BOOL il2cpp) {
    Class controller = objc_getClass("UnityViewControllerBase");
    Class gameClass = objc_getClass("UnityView");
    if (!controller || !gameClass) return;
    // Some players reset the view to the screen scale after the first
    // layout. That leaves touch conversion out of sync with the drawable.
    SEL setScale = @selector(setContentScaleFactor:);
    Method scaleMethod = class_getInstanceMethod(gameClass, setScale);
    using SetScale = void (*)(UIView *, SEL, CGFloat);
    auto applyScale = reinterpret_cast<SetScale>(method_getImplementation(scaleMethod));
    IMP scaleSetter = imp_implementationWithBlock(^(UIView *view, CGFloat scale) {
        if ([view.superview isKindOfClass:AetherUnityViewport.class]) {
            AetherUnityViewport *parent = (AetherUnityViewport *)view.superview;
            if (parent.game == view && parent.drawableScale > 0) scale = std::min(scale, parent.drawableScale);
        }
        applyScale(view, setScale, scale);
    });
    class_replaceMethod(gameClass, setScale, scaleSetter, method_getTypeEncoding(scaleMethod));

    // A player can replace its controller on rotation. Override only the
    // Unity controller's setter, before the SDK installs its initial view.
    Method setter = class_getInstanceMethod(controller, @selector(setView:));
    using SetView = void (*)(UIViewController *, SEL, UIView *);
    auto original = reinterpret_cast<SetView>(method_getImplementation(setter));
    IMP install = imp_implementationWithBlock(^(UIViewController *owner, UIView *view) {
        if ([view isKindOfClass:gameClass]) {
            CGRect bounds = libraryWindow.bounds;
            if (CGRectIsEmpty(bounds)) bounds = view.frame;
            AetherUnityViewport *container = [[AetherUnityViewport alloc] initWithFrame:bounds];
            container.backgroundColor = UIColor.blackColor;
            container.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            container.aspect = aspect;
            // Select once before Unity sizes its first render surface. Keep
            // the lower cap for power saving, thermal pressure and small RAM.
            NSProcessInfo *device = NSProcessInfo.processInfo;
            container.fullHD = il2cpp && device.physicalMemory >= (5ull << 30) &&
                !device.lowPowerModeEnabled && device.thermalState < NSProcessInfoThermalStateSerious;
            container.game = view;
            view.autoresizingMask = UIViewAutoresizingNone;
            [container addSubview:view];
            [container setNeedsLayout];
            [container layoutIfNeeded];
            // Report the fitted drawable before scripts cache Screen.currentResolution.
            // A detached child's layout is not guaranteed to run with its parent.
            [view setNeedsLayout];
            [view layoutIfNeeded];
            view = container;
        }
        original(owner, @selector(setView:), view);
    });
    class_replaceMethod(controller, @selector(setView:), install, method_getTypeEncoding(setter));
}

// The Aether controls remain full-window. Only their virtual mouse positions
// need the inverse viewport transform; real touches already land in UnityView.
static bool UnityGamePoint(double &nx, double &ny) {
    __block double x = nx, y = ny;
    __block bool inside = true;
    void (^convert)(void) = ^{
        UIWindow *window = runtime.appController.window;
        UIView *root = window.rootViewController.viewIfLoaded;
        if (![root isKindOfClass:AetherUnityViewport.class]) return;
        UIView *game = ((AetherUnityViewport *)root).game;
        const CGRect rect = [game convertRect:game.bounds toView:window];
        x = CGRectGetMinX(window.bounds) + x * CGRectGetWidth(window.bounds);
        y = CGRectGetMinY(window.bounds) + y * CGRectGetHeight(window.bounds);
        inside = aether::unity::Viewport{rect.origin.x, rect.origin.y, rect.size.width, rect.size.height}.normalize(x, y);
    };
    if (NSThread.isMainThread) convert();
    else dispatch_sync(dispatch_get_main_queue(), convert);
    nx = x;
    ny = y;
    return inside;
}

static UIInterfaceOrientationMask AetherUnitySupportedOrientations(id, SEL) {
    return unityLocksLandscape ? UIInterfaceOrientationMaskLandscape : UIInterfaceOrientationMaskAll;
}

static UIInterfaceOrientation AetherUnityPreferredOrientation(id self, SEL) {
    UIViewController *vc = [self isKindOfClass:UIViewController.class] ? (UIViewController *)self : nil;
    UIWindowScene *scene = vc.viewIfLoaded.window.windowScene ?: runtime.appController.window.windowScene;
    if (!unityLocksLandscape) {
        UIInterfaceOrientation current = (scene ?: libraryWindow.windowScene).interfaceOrientation;
        return current == UIInterfaceOrientationUnknown ? UIInterfaceOrientationPortrait : current;
    }
    if (scene && scene.interfaceOrientation == UIInterfaceOrientationLandscapeLeft)
        return UIInterfaceOrientationLandscapeLeft;
    return UIInterfaceOrientationLandscapeRight;
}

static void ConfigureUnityViewControllerOrientations(void) {
    static const char *const kUnityViewControllerClasses[] = {
        "UnityViewControllerBase",
        "UnityDefaultViewController",
        "UnityFixedOrientationViewController",
        "UnityPortraitOnlyViewController",
        "UnityPortraitUpsideDownOnlyViewController",
        "UnityLandscapeLeftOnlyViewController",
        "UnityLandscapeRightOnlyViewController",
    };
    Method supportedBase = class_getInstanceMethod(UIViewController.class, @selector(supportedInterfaceOrientations));
    Method preferredBase = class_getInstanceMethod(UIViewController.class, @selector(preferredInterfaceOrientationForPresentation));
    const char *supportedTypes = supportedBase ? method_getTypeEncoding(supportedBase) : "Q@:";
    const char *preferredTypes = preferredBase ? method_getTypeEncoding(preferredBase) : "q@:";
    for (const char *name : kUnityViewControllerClasses) {
        Class cls = objc_getClass(name);
        if (!cls) continue;
        class_replaceMethod(cls, @selector(supportedInterfaceOrientations),
                            reinterpret_cast<IMP>(AetherUnitySupportedOrientations), supportedTypes);
        class_replaceMethod(cls, @selector(preferredInterfaceOrientationForPresentation),
                            reinterpret_cast<IMP>(AetherUnityPreferredOrientation), preferredTypes);
    }
}

static void UpdateUnityOrientation(UIWindow *window) {
    if (!window) return;
    if (@available(iOS 16.0, *)) {
        UIViewController *root = window.rootViewController;
        if (root) [root setNeedsUpdateOfSupportedInterfaceOrientations];
        if (!unityLocksLandscape) return;
        UIWindowScene *scene = window.windowScene;
        if (scene && UIInterfaceOrientationIsPortrait(scene.interfaceOrientation)) {
            UIWindowSceneGeometryPreferencesIOS *prefs =
                [[UIWindowSceneGeometryPreferencesIOS alloc] initWithInterfaceOrientations:UIInterfaceOrientationMaskLandscape];
            [scene requestGeometryUpdateWithPreferences:prefs errorHandler:nil];
        }
    }
}

static void ForwardLifecycle(NSString *name, SEL selector) {
    const BOOL isBecomeActive = [name isEqualToString:UIApplicationDidBecomeActiveNotification];
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *note) {
            id<AUController> controller = runtime.appController;
            if (visibleSession && [controller respondsToSelector:selector]) {
                using Callback = void (*)(id, SEL, UIApplication *);
                reinterpret_cast<Callback>(objc_msgSend)(controller, selector, UIApplication.sharedApplication);
            }
            if (visibleSession && isBecomeActive) {
                [visibleSession activateGameAudio];
                UIWindow *window = runtime.appController.window;
                if (window && !window.isKeyWindow) [window makeKeyAndVisible];
                UpdateUnityOrientation(window);
                EnsureOverlayOrdering(window);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!visibleSession) return;
                    UIWindow *activeWindow = runtime.appController.window;
                    if (activeWindow && !activeWindow.isKeyWindow) [activeWindow makeKeyAndVisible];
                    UpdateUnityOrientation(activeWindow);
                    EnsureOverlayOrdering(activeWindow);
                });
            }
        }];
}
#endif

@implementation AetherUnitySession
- (void)fail:(NSString *)message {
    self.failure = message ?: @"Could not prepare the Unity player.";
    self.state = @"error";
}

- (void)start:(NSString *)source version:(NSString *)version cache:(NSString *)cache saves:(NSString *)saves {
    self.saves = saves;
    self.state = @"preparing";
    NSString *packID = nil;
    BOOL script = NO;
#if TARGET_OS_IPHONE
    script = Exists(Child(source, @"il2cpp_data/Metadata/global-metadata.dat"));
    auto nativeCatalog = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"il2cpp-players.plist")];
    NSDictionary *nativePack = nativeCatalog[version];
    if (script) {
        if (![nativePack[@"version"] length]) { [self fail:@"This build has no matching native IL2CPP player."]; return; }
        self.scriptVersion = nativePack[@"version"];
    }
    self.sharedScripting = [nativePack[@"shared"] boolValue];
#else
    if (Exists(Child(source, @"il2cpp_data/Metadata/global-metadata.dat"))) {
        auto packs = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"il2cpp-players.plist")];
        NSString *player = packs[version][@"player"];
        if (!player.length) { [self fail:@"This build has no matching native IL2CPP player."]; return; }
        script = YES;
        packID = [NSString stringWithFormat:@"il2cpp-metal/1/%@/%@/%@", version, packs[version][@"sdk"], packs[version][@"importer"]];
        self.scriptData = source;
        self.scriptPlayer = Child(Helpers(), player);
        NSString *session = Child(cache, NSUUID.UUID.UUIDString);
        self.scriptError = [session stringByAppendingString:@".error"];
        self.scriptReady = [session stringByAppendingString:@".ready"];
    }
#endif
    NSDictionary *catalog = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"legacy-players.plist")];
#if TARGET_OS_IPHONE
    NSDictionary *legacy = script ? nativePack : catalog[version];
#else
    NSDictionary *legacy = script ? nil : catalog[version];
#endif
    self.legacySource = legacy ? source : nil;
    if (legacy) {
        packID = [NSString stringWithFormat:@"legacy-metal/8/%@/%@/%@/%@/%@", version, legacy[@"sdk"], legacy[@"compat"] ?: @"", legacy[@"importer"] ?: @"", legacy[@"drawing"] ?: @""];
    } else if (!script && [version isEqualToString:@"2022.3.62f3"]) {
        packID = [NSString stringWithContentsOfFile:Child(Resources(), @"pack-id") encoding:NSUTF8StringEncoding error:nil];
    }
    if (!packID.length) { [self fail:@"This Aether build has no matching Unity player."]; return; }
#if TARGET_OS_IPHONE
    if (legacy) {
        if (![legacy[@"backend"] isEqual:(script ? @"il2cpp" : @"mono-interpreter")] || ![legacy[@"framework"] length]) {
            [self fail:@"The installed Unity player needs a matching scripting interpreter."]; return;
        }
        self.legacyFramework = legacy[@"framework"];
        packID = UnityIOSImportPackID(packID, legacy,
            [NSString stringWithContentsOfFile:Child(Resources(), @"pack-id") encoding:NSUTF8StringEncoding error:nil]);
    }
    NSString *host = Child(Resources(), @"Data");
    const BOOL coldLegacy = legacy && !runtime;
    self.source = source;
    if (runtime && (![loadedSource isEqual:source] || ![loadedSaves isEqual:saves])) {
        self.state = @"restart_required";
        return;
    }
#else
    NSString *hostApp = legacy ? Child(Helpers(), legacy[@"player"]) : Child(Helpers(), @"EmuHost.app");
    NSString *host = Child(hostApp, @"Contents/Resources/Data");
#endif
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("org.aether.unity-import", DISPATCH_QUEUE_SERIAL); });
    dispatch_async(queue, ^{
        if (self.cancelled) return;
        NSError *error = nil;
        NSArray *sidecars = @[];
        if (legacy[@"managed"]) sidecars = DesktopSidecars(source);
        NSArray *identity = sidecars;
#if TARGET_OS_IPHONE
        if (script) {
            NSString *parent = source.stringByDeletingLastPathComponent;
            for (NSString *item in [Files() contentsOfDirectoryAtPath:parent error:&error]) {
                if ([item caseInsensitiveCompare:@"GameAssembly.dll"] == NSOrderedSame) {
                    identity = @[Child(parent, item)];
                    break;
                }
            }
            if (!identity.count) { dispatch_async(dispatch_get_main_queue(), ^{
                [self fail:@"This Unity game requires a separate GameAssembly.dll."];
            }); return; }
        }
#endif
        NSString *key = ImportKey(source, packID, identity, &error);
        NSString *root = key ? Child(cache, key) : nil;
        NSString *temporary = Child(cache, [@"preparing-" stringByAppendingString:NSUUID.UUID.UUIDString]);
        NSString *loose = [temporary stringByAppendingString:@"-source"];
        NSString *problem = error.localizedDescription;
        if (!problem && ![Files() createDirectoryAtPath:saves withIntermediateDirectories:YES attributes:nil error:&error])
            problem = error.localizedDescription;
        if (!problem && !Exists(Child(root, @"complete.json"))) {
            if (![Files() createDirectoryAtPath:cache withIntermediateDirectories:YES attributes:nil error:&error])
                problem = error.localizedDescription;
            NSString *input = source;
            aether::unity::ConvertStream textureImporter = nullptr;
#if TARGET_OS_IPHONE
            NSString *module = Child(NSBundle.mainBundle.privateFrameworksPath, @"AetherUnityImport.framework/AetherUnityImport");
            void *handle = (!problem && !self.cancelled) ? dlopen(module.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL) : nullptr;
            if (legacy && handle && [version hasPrefix:@"6000."])
                textureImporter = reinterpret_cast<aether::unity::ConvertStream>(dlsym(handle, "EmuImportPackedTextures"));
#endif
            if (!problem && !self.cancelled && !Exists(Child(source, @"globalgamemanagers"))) {
                problem = PreparePacked(source, loose, textureImporter);
                input = loose;
            }
            if (!problem && !self.cancelled) {
#if TARGET_OS_IPHONE
                using Import = int (*)(const char *, const char *, const char *, int);
                auto convert = handle ? reinterpret_cast<Import>(dlsym(handle, "EmuImportApple")) : nullptr;
                if (legacy) {
                    using LegacyImport = int (*)(const char *, char *, size_t);
                    using VersionResource = int (*)(const char *, const char *, char *, size_t);
                    auto shaders = handle ? reinterpret_cast<LegacyImport>(dlsym(handle, "EmuImportLegacyMetal")) : nullptr;
                    auto versionRes = handle ? reinterpret_cast<VersionResource>(dlsym(handle, "EmuPrepareVersionResource")) : nullptr;
                    problem = shaders ? PrepareLegacyData(input, [input isEqualToString:loose], temporary, self.scriptVersion ?: version, legacy[@"managed"], script)
                                      : @"The legacy Unity Metal importer could not be loaded.";
                    char reason[1024] = {};
                    for (NSString *sidecar in sidecars) {
                        if (problem) break;
                        NSString *dest = Child(temporary, sidecar.lastPathComponent);
                        if ([sidecar.pathExtension.lowercaseString isEqualToString:@"exe"]) {
                            if (!versionRes) problem = @"The Unity version resource helper could not be loaded.";
                            else if (versionRes(sidecar.fileSystemRepresentation, dest.fileSystemRepresentation, reason, sizeof(reason)))
                                problem = [NSString stringWithUTF8String:reason] ?: @"Could not prepare the game version resource.";
                        } else if (!CopyImport(sidecar, dest, &error)) {
                            problem = error.localizedDescription;
                        }
                    }
                    if (!problem && shaders(Child(temporary, @"Data").fileSystemRepresentation, reason, sizeof(reason)))
                        problem = [NSString stringWithUTF8String:reason] ?: @"Could not convert legacy Unity shaders.";
                } else if (!convert) problem = @"The bundled AetherUnity importer could not be loaded.";
                else if (convert(input.fileSystemRepresentation, host.fileSystemRepresentation, temporary.fileSystemRepresentation, 9))
                    problem = @"AetherUnity could not import this game.";
#else
                if (legacy) {
                    problem = PrepareLegacyData(input, [input isEqualToString:loose], temporary, version, legacy[@"managed"]);
                    if (!problem) problem = Run(Child(Helpers(), @"emuimport"), @[@"legacy-metal-data", Child(temporary, @"Data")]);
                } else if (script) {
                    NSString *data = Child(temporary, @"Data");
                    if ([input isEqualToString:loose]) {
                        if (![Files() createDirectoryAtPath:temporary withIntermediateDirectories:YES attributes:nil error:&error] ||
                            ![Files() moveItemAtPath:loose toPath:data error:&error]) problem = error.localizedDescription;
                        else problem = Run(Child(Helpers(), @"emuimport"), @[@"il2cpp-metal-data", data]);
                    } else problem = Run(Child(Helpers(), @"emuimport"), @[@"il2cpp-metal-import", input, data]);
                } else {
                    problem = Run(Child(Helpers(), @"emuimport"), @[@"apple-import", input, host, temporary, @"2"]);
                }
#endif
                if ((legacy || script) && !problem && ![@"{}" writeToFile:Child(temporary, @"complete.json") atomically:YES encoding:NSUTF8StringEncoding error:&error])
                    problem = error.localizedDescription;
                if (problem) {
                    NSString *reason = [NSString stringWithContentsOfFile:Child(temporary, @"error.txt") encoding:NSUTF8StringEncoding error:nil];
                    if (reason.length) problem = reason;
                } else if (!Exists(Child(temporary, @"complete.json"))) {
                    problem = @"The importer exited without a completed game.";
                }
            }
#if TARGET_OS_IPHONE
            if (handle) dlclose(handle);
#endif
#if !TARGET_OS_IPHONE
            if (!script && !problem && !self.cancelled) {
                NSString *app = Child(temporary, @"Player.app");
                if (![Files() copyItemAtPath:hostApp toPath:app error:&error]) problem = error.localizedDescription;
                NSString *data = Child(app, @"Contents/Resources/Data");
                if (!problem && Exists(data) && ![Files() removeItemAtPath:data error:&error]) problem = error.localizedDescription;
                if (!problem && ![Files() moveItemAtPath:Child(temporary, @"Data") toPath:data error:&error]) problem = error.localizedDescription;
                if (!problem && legacy) problem = ConfigureLegacyMacApp(app, Child(Helpers(), @"EffekseerUnity"));
                for (NSString *sidecar in sidecars) {
                    if (problem) break;
                    NSString *dest = Child(temporary,sidecar.lastPathComponent);
                    if ([sidecar.pathExtension.lowercaseString isEqualToString:@"exe"])
                        problem = Run(Child(Helpers(), @"emuimport"), @[@"version-resource", sidecar, dest]);
                    else if (!CopyImport(sidecar,dest,&error)) problem = error.localizedDescription;
                }
                if (!problem) problem = Run(@"/usr/bin/codesign", @[@"--force", @"--sign", @"-", app]);
                if (!problem && sidecars.count) {
                    // CatSystem locates its archives relative to the parent of Application.dataPath.
                    if (![Files() createSymbolicLinkAtPath:Child(app,@"CatSystem") withDestinationPath:@"../CatSystem" error:&error])
                        problem = error.localizedDescription;
                }
            }
#endif
            if (!problem && !self.cancelled && ![Files() moveItemAtPath:temporary toPath:root error:&error]) {
                if (!Exists(Child(root, @"complete.json"))) problem = error.localizedDescription;
            }
            [Files() removeItemAtPath:temporary error:nil];
            [Files() removeItemAtPath:loose error:nil];
        }
#if TARGET_OS_IPHONE
        // Keep the last usable import until promotion succeeds. The import
        // queue is serial. Check for a live player on the main thread too.
        if (coldLegacy && !problem && !self.cancelled) {
            __block BOOL inUse;
            dispatch_sync(dispatch_get_main_queue(), ^{ inUse = runtime != nil; });
            if (!inUse && !self.cancelled) RemoveObsoleteUnityImports(cache, key);
        }
#else
        if (legacy && !problem && !self.cancelled) {
            NSMutableSet *running = [NSMutableSet set];
            for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
                NSString *path = app.bundleURL.URLByResolvingSymlinksInPath.path;
                if (path.length) [running addObject:path];
            }
            RemoveObsoleteUnityImports(cache, key, running);
        }
#endif
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancelled) return;
            if (problem) [self fail:problem];
            else [self play:root];
        });
    });
}

#if TARGET_OS_IPHONE
- (void)activateGameAudio {
    if (visibleSession != self || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    AVAudioSession *audio = AVAudioSession.sharedInstance;
    NSError *error = nil;
    // Respect recording and voice chat. Only replace the categories that
    // mute the whole player when the iPhone's ringer is silenced.
    if ([audio.category isEqual:AVAudioSessionCategoryAmbient] ||
        [audio.category isEqual:AVAudioSessionCategorySoloAmbient]) {
        [audio setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault
                   options:AVAudioSessionCategoryOptionMixWithOthers error:&error];
    }
    if (!error) [audio setActive:YES error:&error];
    if (error) NSLog(@"[AetherUnity] Audio activation failed: %@", error.localizedDescription);
}

- (void)gameAudioRouteChanged:(NSNotification *)note {
    if ([note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue] !=
        AVAudioSessionRouteChangeReasonCategoryChange) return;
    // Some players set Ambient during deferred initialization. Do not
    // reactivate audio on unplug, interruption, or our own Playback change.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *category = AVAudioSession.sharedInstance.category;
        if ([category isEqual:AVAudioSessionCategoryAmbient] || [category isEqual:AVAudioSessionCategorySoloAmbient])
            [self activateGameAudio];
    });
}

- (void)rememberLibraryAudio {
    if (self.libraryAudioCategory) return;
    AVAudioSession *audio = AVAudioSession.sharedInstance;
    self.libraryAudioCategory = audio.category;
    self.libraryAudioMode = audio.mode;
    self.libraryAudioOptions = audio.categoryOptions;
    self.libraryAudioPolicy = audio.routeSharingPolicy;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(gameAudioRouteChanged:)
        name:AVAudioSessionRouteChangeNotification object:audio];
}

- (void)restoreLibraryAudio {
    AVAudioSession *audio = AVAudioSession.sharedInstance;
    [NSNotificationCenter.defaultCenter removeObserver:self name:AVAudioSessionRouteChangeNotification object:audio];
    if (!self.libraryAudioCategory) return;
    NSError *error = nil;
    [audio setCategory:self.libraryAudioCategory mode:self.libraryAudioMode
        routeSharingPolicy:self.libraryAudioPolicy options:self.libraryAudioOptions error:&error];
    self.libraryAudioCategory = nil;
    self.libraryAudioMode = nil;
    if (error) NSLog(@"[AetherUnity] Audio restore failed: %@", error.localizedDescription);
}

- (void)play:(NSString *)directory landscapeAttempts:(int)attempts {
    if (self.cancelled) return;
    // Importing is asynchronous. Recheck the binding, including changes to
    // files in the same game directory, before touching any runtime state.
    if (runtime && (![directory isEqual:loadedImport] || ![self.source isEqual:loadedSource] ||
                    ![self.saves isEqual:loadedSaves])) {
        self.state = @"restart_required";
        return;
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) libraryWindow = window;
    }
    if (!libraryWindow) libraryWindow = UIApplication.sharedApplication.keyWindow;
    if (!libraryWindow) { [self fail:@"Aether has no active window for the Unity player."]; return; }
    // Capture Godot's policy before Unity takes over the scene, including on resume.
    unityLocksLandscape = UIDevice.currentDevice.userInterfaceIdiom != UIUserInterfaceIdiomPad ||
        !(libraryWindow.rootViewController.supportedInterfaceOrientations & UIInterfaceOrientationMaskPortrait);
    if (!runtime) {
        UIWindowScene *hostScene = libraryWindow.windowScene;
        if (unityLocksLandscape && hostScene && UIInterfaceOrientationIsPortrait(hostScene.interfaceOrientation) && attempts < 8) {
            UpdateUnityOrientation(libraryWindow);
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(50 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                if (!self.cancelled) [self play:directory landscapeAttempts:attempts + 1];
            });
            return;
        }
        if (NSString *problem = BindScripting(self, directory)) { [self fail:problem]; return; }
        NSString *frameworkName = self.legacyFramework ?: @"UnityFramework";
        NSBundle *bundle = [NSBundle bundleWithPath:Child(NSBundle.mainBundle.privateFrameworksPath,
            [frameworkName stringByAppendingPathExtension:@"framework"])];
        NSError *error = nil;
        if (![bundle loadAndReturnError:&error]) { [self fail:error.localizedDescription]; return; }
        ConfigureUnityViewControllerOrientations();
        if (self.legacyFramework) {
            NSString *problem = MountPortableSaves(directory, self.saves, self.legacySource);
            if (!problem && !self.scriptVersion) problem = ConfigureLegacyInterpreter(directory);
            if (problem) { [self fail:problem]; return; }
        } else if (!InstallUnityPluginResolver(bundle)) { [self fail:@"The Unity native plugin adapter could not be loaded."]; return; }
        Class<AURuntime> cls = (Class<AURuntime>)bundle.principalClass;
        id<AURuntime> instance = [cls respondsToSelector:@selector(getInstance)] ? [cls getInstance] : nil;
        if (!instance) {
            [self fail:@"The bundled Unity framework has no runtime entry point."]; return;
        }
        if (Exists(Child(directory, @"CatSystem"))) {
            NSString *config = Child(self.saves, @"config");
            NSString *problem = PrepareCatSystemConfig(config, Child(directory, @"Data"));
            if (problem) { [self fail:problem]; return; }
            setenv("XDG_CONFIG_HOME", config.fileSystemRepresentation, 1);
        }
        runtime = instance;
        loadedImport = directory;
        loadedSource = self.source;
        loadedSaves = self.saves;
        if (!savedWorkingDirectory) savedWorkingDirectory = Files().currentDirectoryPath;
        chdir(directory.fileSystemRepresentation);
        setenv("AETHER_UNITY_IMPORT_ROOT", directory.fileSystemRepresentation, 1);
        setenv("EMU_APPLE_SAVE_ROOT", self.saves.fileSystemRepresentation, 1);
        setenv("EMU_APPLE_DATA_ROOT", directory.fileSystemRepresentation, 1);
        setenv("EMU_GAME_DATA", Child(directory, @"Data").fileSystemRepresentation, 1);
        setenv("XDG_DATA_HOME", Child(self.saves, @"data").fileSystemRepresentation, 1);
        NSData *data = [NSData dataWithContentsOfFile:Child(directory, @"display.json")];
        NSDictionary *display = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSNumber *aspect = display[@"aspect"];
        if (aspect.doubleValue < .2 || aspect.doubleValue > 5) aspect = @(16.0/9.0);
        setenv("EMU_APPLE_ASPECT", aspect.stringValue.UTF8String, 1);
        if (self.legacyFramework) FitLegacyUnityView(aspect.doubleValue, self.scriptVersion.length > 0);
        [self rememberLibraryAudio];
        [runtime setExecuteHeader:&_mh_execute_header];
        if ([runtime respondsToSelector:@selector(setHostWindow:)]) [runtime setHostWindow:libraryWindow];
        static char name[] = "Aether";
        static char *arguments[] = {name, nullptr};
        {
            aether::unity::SceneKeyboardStartup keyboard(bundle);
            [runtime runEmbeddedWithArgc:1 argv:arguments appLaunchOpts:nil];
        }
        ForwardLifecycle(UIApplicationDidBecomeActiveNotification, @selector(applicationDidBecomeActive:));
        ForwardLifecycle(UIApplicationWillResignActiveNotification, @selector(applicationWillResignActive:));
        ForwardLifecycle(UIApplicationDidEnterBackgroundNotification, @selector(applicationDidEnterBackground:));
        ForwardLifecycle(UIApplicationWillEnterForegroundNotification, @selector(applicationWillEnterForeground:));
        ForwardLifecycle(UIApplicationDidReceiveMemoryWarningNotification, @selector(applicationDidReceiveMemoryWarning:));
    }
    [self rememberLibraryAudio];
    visibleSession = self;
    chdir(directory.fileSystemRepresentation);
    if (unityClearInjectedInput) unityClearInjectedInput();
    [runtime pause:NO];
    [runtime showUnityWindow];
    [self activateGameAudio];
    UIWindow *window = runtime.appController.window;
    if (!window) { [self close]; [self fail:@"Unity could not present its player window."]; return; }
    UpdateUnityOrientation(window);
    [controlsOverlay removeFromSuperview];
    controlsOverlay = [[AetherUnityControlsOverlay alloc] initWithFrame:window.bounds];
    [window addSubview:controlsOverlay];
    [returnButton removeFromSuperview];
    returnButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [returnButton setTitle:@"‹ Aether" forState:UIControlStateNormal];
    [returnButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    returnButton.backgroundColor = [UIColor colorWithWhite:0 alpha:.65];
    returnButton.layer.cornerRadius = 8;
    returnButton.clipsToBounds = YES;
    returnButton.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    returnButton.translatesAutoresizingMaskIntoConstraints = NO;
    [returnButton addTarget:self action:@selector(onReturnButtonTapped) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:returnButton];
    returnButtonWidthConstraint = [returnButton.widthAnchor constraintEqualToConstant:82.0];
    returnButtonHeightConstraint = [returnButton.heightAnchor constraintEqualToConstant:38.0];
    [NSLayoutConstraint activateConstraints:@[
        [returnButton.leadingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.leadingAnchor constant:8],
        [returnButton.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:4],
        returnButtonWidthConstraint,
        returnButtonHeightConstraint]];
    EnsureOverlayOrdering(window);
    SetReturnButtonExpanded(YES, NO);
    self.state = @"running";
}

- (void)play:(NSString *)directory {
    [self play:directory landscapeAttempts:0];
}
#else
- (void)play:(NSString *)directory {
    NSBundle *app = [NSBundle bundleWithPath:self.scriptPlayer ?: Child(directory, @"Player.app")];
    if (!app.executableURL) { [self fail:@"The prepared Unity player has no executable."]; return; }
    if (self.legacySource) {
        NSString *problem = MountPortableSaves(app.bundlePath, self.saves, self.legacySource);
        if (problem) { [self fail:problem]; return; }
    }
    NSTask *task = [NSTask new];
    task.executableURL = app.executableURL;
    task.currentDirectoryURL = app.bundleURL.URLByDeletingLastPathComponent;
    task.arguments = @[@"-logFile", Child(directory, @"Player.log")];
    NSMutableDictionary *environment = NSProcessInfo.processInfo.environment.mutableCopy;
    environment[@"EMU_APPLE_SAVE_ROOT"] = self.saves;
    // Core Foundation resolves persistentDataPath from the child home.
    // The standalone Mono adapter opens PlayerPrefs in the same game directory.
    environment[@"CFFIXED_USER_HOME"] = self.saves;
    environment[@"EMU_GAME_DATA"] = Child(app.resourcePath, @"Data");
    if (self.scriptData) {
        task.arguments = @[@"-dataFolder", self.scriptData, @"-force-metal", @"-logFile", Child(directory, @"Player.log")];
        task.currentDirectoryURL = [NSURL fileURLWithPath:self.saves isDirectory:YES];
        environment[@"AETHER_UNITY_IL2CPP_DATA"] = self.scriptData;
        environment[@"AETHER_UNITY_IL2CPP_OVERLAY"] = Child(directory, @"Data");
        environment[@"AETHER_UNITY_IL2CPP_ERROR_FILE"] = self.scriptError;
        environment[@"AETHER_UNITY_IL2CPP_READY_FILE"] = self.scriptReady;
        environment[@"AETHER_UNITY_IL2CPP_HELPER"] = @"1";
    }
    if (self.legacySource) {
        environment[@"FONTCONFIG_FILE"] = Child(app.resourcePath, @"fonts.conf");
        environment[@"XDG_CACHE_HOME"] = Child(directory, @"Library/Caches");
        if (Exists(Child(app.bundlePath, @"CatSystem"))) {
            // Mono resolves ApplicationData through XDG on this platform.
            NSString *config = Child(self.saves, @"config");
            NSString *problem = PrepareCatSystemConfig(config,environment[@"EMU_GAME_DATA"]);
            if (problem) { [self fail:problem]; return; }
            environment[@"XDG_CONFIG_HOME"] = config;
        }
    }
    task.environment = environment;
    task.terminationHandler = ^(NSTask *finished) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancelled) return;
            NSString *scriptFailure = self.scriptError ?
                [NSString stringWithContentsOfFile:self.scriptError encoding:NSUTF8StringEncoding error:nil] : nil;
            if (scriptFailure.length) [self fail:scriptFailure];
            else if (finished.terminationStatus == 0 && (!self.scriptData || Exists(self.scriptReady))) self.state = @"closed";
            else [self fail:[NSString stringWithFormat:@"Unity player exited (%d). See %@", finished.terminationStatus, Child(directory, @"Player.log")]];
            self.player = nil;
        });
    };
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) { [self fail:error.localizedDescription]; return; }
    self.player = task;
    [[NSRunningApplication runningApplicationWithProcessIdentifier:task.processIdentifier] activateWithOptions:0];
    if (self.scriptData) return;
    self.state = @"running";
}
#endif

#if TARGET_OS_IPHONE
- (void)onReturnButtonTapped {
    if (!returnButtonExpanded) {
        SetReturnButtonExpanded(YES, YES);
        return;
    }
    [self close];
}
#endif

- (void)close {
    self.cancelled = YES;
#if TARGET_OS_IPHONE
    if (visibleSession == self) {
        CancelReturnButtonAutoHide();
        if (unityClearInjectedInput) unityClearInjectedInput();
        [runtime pause:YES];
        [controlsOverlay clearTouches];
        [controlsOverlay removeFromSuperview];
        controlsOverlay = nil;
        [returnButton removeFromSuperview];
        returnButton = nil;
        returnButtonWidthConstraint = nil;
        returnButtonHeightConstraint = nil;
        returnButtonExpanded = NO;
        [libraryWindow makeKeyAndVisible];
        if (savedWorkingDirectory.length) chdir(savedWorkingDirectory.fileSystemRepresentation);
        visibleSession = nil;
        [self restoreLibraryAudio];
    }
#else
    if (self.player.running) [self.player terminate];
    self.player = nil;
    if (self.scriptError) [Files() removeItemAtPath:self.scriptError error:nil];
    if (self.scriptReady) [Files() removeItemAtPath:self.scriptReady error:nil];
#endif
    self.state = @"closed";
}
@end

namespace godot {
class AetherUnityPlayer : public RefCounted {
    GDCLASS(AetherUnityPlayer, RefCounted)
    AetherUnitySession *session = nil;
protected:
    static void _bind_methods() {
        ClassDB::bind_method(D_METHOD("open", "source", "version", "cache", "saves"), &AetherUnityPlayer::open);
        ClassDB::bind_method(D_METHOD("can_load_mono", "version"), &AetherUnityPlayer::can_load_mono);
        ClassDB::bind_method(D_METHOD("get_versions"), &AetherUnityPlayer::get_versions);
        ClassDB::bind_method(D_METHOD("get_il2cpp_versions"), &AetherUnityPlayer::get_il2cpp_versions);
        ClassDB::bind_method(D_METHOD("get_state"), &AetherUnityPlayer::get_state);
        ClassDB::bind_static_method("AetherUnityPlayer", D_METHOD("private_file_bytes", "path"), &AetherUnityPlayer::private_file_bytes);
#if TARGET_OS_IPHONE
        ClassDB::bind_static_method("AetherUnityPlayer", D_METHOD("switch_request_path"), &AetherUnityPlayer::switch_request_path);
        ClassDB::bind_static_method("AetherUnityPlayer", D_METHOD("repair_imported_saves", "game"), &AetherUnityPlayer::repair_imported_saves);
#endif
        ClassDB::bind_method(D_METHOD("get_error"), &AetherUnityPlayer::get_error);
        ClassDB::bind_method(D_METHOD("present_controls", "image", "regions"), &AetherUnityPlayer::present_controls);
        ClassDB::bind_method(D_METHOD("set_controls_visible", "visible"), &AetherUnityPlayer::set_controls_visible);
        ClassDB::bind_method(D_METHOD("get_overlay_metrics"), &AetherUnityPlayer::get_overlay_metrics);
        ClassDB::bind_method(D_METHOD("poll_overlay_events"), &AetherUnityPlayer::poll_overlay_events);
        ClassDB::bind_method(D_METHOD("send_key_event", "pressed", "key_code", "modifiers"), &AetherUnityPlayer::send_key_event);
        ClassDB::bind_method(D_METHOD("send_pointer_event", "kind", "nx", "ny", "dx", "dy", "button", "pressed"), &AetherUnityPlayer::send_pointer_event);
        ClassDB::bind_method(D_METHOD("close"), &AetherUnityPlayer::close);
    }
public:
    static int64_t private_file_bytes(const String &path) {
        return UnityPrivateFileBytes(path.utf8().get_data());
    }
    PackedStringArray get_versions() const {
        PackedStringArray result;
        auto catalog = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"legacy-players.plist")];
        for (NSString *version in [catalog.allKeys sortedArrayUsingSelector:@selector(compare:)])
            result.push_back(String::utf8(version.UTF8String));
        if (Exists(Child(Resources(), @"pack-id"))) result.push_back("2022.3.62f3");
        return result;
    }
    PackedStringArray get_il2cpp_versions() const {
        PackedStringArray result;
        auto catalog = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"il2cpp-players.plist")];
        for (NSString *version in [catalog.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
#if TARGET_OS_IPHONE
            NSDictionary *record = catalog[version];
            if (![record[@"backend"] isEqual:@"il2cpp"] || ![record[@"framework"] length] || ![record[@"version"] length]) continue;
            if (!Exists(ScriptingPath(record[@"framework"])) || !Exists(ScriptingPath(@"AetherUnityIL2CPP"))) continue;
            if ([record[@"shared"] boolValue] && !Exists(ScriptingPath(@"AetherUnityScripting"))) continue;
            if (Exists(Child(Child(Child(Resources(), @"legacy"), record[@"version"]), @"unity default resources")))
                result.push_back(String::utf8(version.UTF8String));
#else
            NSString *app = Child(Helpers(), catalog[version][@"player"]);
            if (Exists(Child(app, @"Contents/Frameworks/GameAssembly.dylib"))) result.push_back(String::utf8(version.UTF8String));
#endif
        }
        return result;
    }
    bool can_load_mono(const String &version) const {
        if (version == "2022.3.62f3") return Exists(Child(Resources(), @"pack-id"));
        auto catalog = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"legacy-players.plist")];
        NSString *backend = catalog[@(version.utf8().get_data())][@"backend"];
#if TARGET_OS_IPHONE
        return [backend isEqual:@"mono-interpreter"] &&
            Exists(Child(NSBundle.mainBundle.privateFrameworksPath, @"AetherUnityManaged.framework/AetherUnityManaged"));
#else
        return [backend isEqual:@"mono"];
#endif
    }
    void open(const String &source, const String &version, const String &cache, const String &saves) {
        close();
        session = [AetherUnitySession new];
#if TARGET_OS_IPHONE
        // Read the binding on the same queue that publishes it in play:.
        AetherUnitySession *pending = session;
        NSString *data = @(source.utf8().get_data()), *sdk = @(version.utf8().get_data());
        NSString *imports = @(cache.utf8().get_data()), *bank = @(saves.utf8().get_data());
        pending.state = @"preparing";
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!pending.cancelled) [pending start:data version:sdk cache:imports saves:bank];
        });
#else
        [session start:@(source.utf8().get_data()) version:@(version.utf8().get_data()) cache:@(cache.utf8().get_data()) saves:@(saves.utf8().get_data())];
#endif
    }
#if TARGET_OS_IPHONE
    static bool repair_imported_saves(const String &game) {
        NSURL *docs = [Files() URLForDirectory:NSDocumentDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:NO error:nil];
        if (!docs) return false;
        aether::ios_saves::Directory documents(docs.fileSystemRepresentation);
        if (documents.fd < 0) return false;
        aether::ios_saves::Directory games(documents.fd, "Games");
        return games.fd >= 0 && aether::ios_saves::repair(games.fd, game.utf8().get_data());
    }
    static String switch_request_path() {
        // Keep one-shot launch requests out of the shared Documents directory.
        NSURL *cache = [Files() URLForDirectory:NSCachesDirectory inDomain:NSUserDomainMask appropriateForURL:nil create:YES error:nil];
        return cache ? String::utf8(Child(cache.path, @"aether-unity-switch").UTF8String) : String();
    }
#endif
    String get_state() const {
#if !TARGET_OS_IPHONE
        if ([session.state isEqual:@"preparing"] && session.scriptReady && Exists(session.scriptReady)) return "running";
#endif
        return String::utf8(session.state.UTF8String ?: "closed");
    }
    String get_error() const { return String::utf8(session.failure.UTF8String ?: ""); }
    void present_controls(const Ref<Image> &image, const Array &regions) {
#if TARGET_OS_IPHONE
        if (image.is_null() || image->is_empty()) return;
        Ref<Image> rgba = image;
        if (rgba->get_format() != Image::FORMAT_RGBA8) {
            rgba = image->duplicate();
            rgba->convert(Image::FORMAT_RGBA8);
        }
        const int width = rgba->get_width(), height = rgba->get_height();
        if (width <= 0 || height <= 0) return;
        const PackedByteArray pixels = rgba->get_data();
        NSData *data = [NSData dataWithBytes:pixels.ptr() length:(NSUInteger)pixels.size()];
        NSMutableArray<NSArray<NSNumber *> *> *rects = [NSMutableArray arrayWithCapacity:(NSUInteger)regions.size()];
        for (int i = 0; i < regions.size(); ++i) {
            Array r = regions[i];
            if (r.size() == 4) {
                [rects addObject:@[@((double)r[0]), @((double)r[1]), @((double)r[2]), @((double)r[3])]];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!controlsOverlay || !visibleSession) return;
            CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
            CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
            CGImageRef cgImage = CGImageCreate(width, height, 8, 32, (size_t)width * 4, color,
                kCGImageAlphaPremultipliedLast, provider, nullptr, false, kCGRenderingIntentDefault);
            [CATransaction begin];
            [CATransaction setDisableActions:YES];
            controlsOverlay.layer.contents = (__bridge id)cgImage;
            controlsOverlay.regions = rects;
            controlsOverlay.hidden = rects.count == 0;
            UIWindow *window = runtime.appController.window;
            EnsureOverlayOrdering(window);
            [CATransaction commit];
            CGImageRelease(cgImage);
            CGDataProviderRelease(provider);
            CGColorSpaceRelease(color);
        });
#else
        (void)image; (void)regions;
#endif
    }
    void set_controls_visible(bool visible) {
#if TARGET_OS_IPHONE
        dispatch_async(dispatch_get_main_queue(), ^{
            if (controlsOverlay) controlsOverlay.hidden = !visible;
        });
#else
        (void)visible;
#endif
    }
    Dictionary get_overlay_metrics() const {
        Dictionary result;
#if TARGET_OS_IPHONE
        __block BOOL hasWindow = NO;
        __block double width = 0.0, height = 0.0, sx = 0.0, sy = 0.0, sw = 0.0, sh = 0.0, scale = 2.0;
        void (^readMetrics)(void) = ^{
            UIWindow *window = runtime.appController.window;
            if (!window) return;
            EnsureOverlayOrdering(window);
            CGRect bounds = window.bounds;
            if (bounds.size.width <= 0 || bounds.size.height <= 0) return;
            CGRect safe = window.safeAreaLayoutGuide.layoutFrame;
            if (safe.size.width <= 0 || safe.size.height <= 0) safe = bounds;
            hasWindow = YES;
            width = bounds.size.width;
            height = bounds.size.height;
            sx = safe.origin.x;
            sy = safe.origin.y;
            sw = safe.size.width;
            sh = safe.size.height;
            scale = (double)(window.screen ? window.screen.scale : 2.0);
        };
        if (NSThread.isMainThread) readMetrics();
        else dispatch_sync(dispatch_get_main_queue(), readMetrics);
        if (hasWindow) {
            result["width"] = width;
            result["height"] = height;
            result["safe_x"] = sx;
            result["safe_y"] = sy;
            result["safe_w"] = sw;
            result["safe_h"] = sh;
            result["scale"] = scale;
        }
#endif
        return result;
    }
    Array poll_overlay_events() {
        Array result;
#if TARGET_OS_IPHONE
        std::vector<UnityOverlayTouch> pending;
        {
            std::lock_guard<std::mutex> lock(overlayTouchMutex);
            pending.swap(overlayTouches);
        }
        for (const auto &t : pending) {
            Dictionary d;
            d["index"] = t.index;
            d["phase"] = t.phase;
            d["x"] = t.x;
            d["y"] = t.y;
            result.push_back(d);
        }
#endif
        return result;
    }
    void send_key_event(bool pressed, int key_code, int modifiers) {
#if TARGET_OS_IPHONE
        (void)modifiers;
        if (unityInjectKey) unityInjectKey(key_code, pressed ? 1 : 0);
#else
        (void)pressed; (void)key_code; (void)modifiers;
#endif
    }
    void send_pointer_event(int kind, double nx, double ny, double dx, double dy, int button, bool pressed) {
#if TARGET_OS_IPHONE
        (void)dx;
        // Negative coordinates on button events mean "use current position".
        // Always forward a release, even when a drag ends in the letterbox.
        if (kind == 0 || (kind == 1 && nx >= 0 && ny >= 0) || (kind == 3 && pressed)) {
            if (!UnityGamePoint(nx, ny) && kind == 1) {
                if (pressed) return;
                nx = ny = -1;
            }
        }
        if (kind == 0) {
            if (unityInjectMousePosition) unityInjectMousePosition((float)nx, (float)ny, 1);
        } else if (kind == 1) {
            if (nx >= 0.0 && ny >= 0.0 && unityInjectMousePosition) unityInjectMousePosition((float)nx, (float)ny, 1);
            if (unityInjectMouseButton) unityInjectMouseButton(button, pressed ? 1 : 0);
        } else if (kind == 2) {
            if (unityInjectScroll) unityInjectScroll((float)dy);
        } else if (kind == 3) {
            if (unityInjectMousePosition) unityInjectMousePosition((float)nx, (float)ny, pressed ? 1 : 0);
        }
#else
        (void)kind; (void)nx; (void)ny; (void)dx; (void)dy; (void)button; (void)pressed;
#endif
    }
    void close() { [session close]; session = nil; }
    ~AetherUnityPlayer() override { close(); }
};
void RegisterAetherUnityPlayer() { ClassDB::register_class<AetherUnityPlayer>(); }
}
