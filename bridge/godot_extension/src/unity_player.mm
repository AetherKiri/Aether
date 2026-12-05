#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <TargetConditionals.h>
#include <sys/clonefile.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#import <dlfcn.h>
#include <strings.h>
#include <string>
#import <mach-o/ldsyms.h>
#import <objc/message.h>
#else
#import <AppKit/AppKit.h>
#endif
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include "../../unity_runtime/packed_data.h"
#include "../../unity_runtime/legacy_settings.h"
#include "../../unity_runtime/legacy_plugin_exports.h"

static NSFileManager *Files() { return NSFileManager.defaultManager; }
static NSString *Child(NSString *base, NSString *child) { return [base stringByAppendingPathComponent:child]; }
static BOOL Exists(NSString *path) { return [Files() fileExistsAtPath:path]; }
static NSString *Resources() { return Child(NSBundle.mainBundle.resourcePath, @"aether-unity"); }

static BOOL CopyImport(NSString *source, NSString *destination, NSError **error) {
    if (clonefile(source.fileSystemRepresentation, destination.fileSystemRepresentation, CLONE_NOFOLLOW) == 0) return YES;
    return [Files() copyItemAtPath:source toPath:destination error:error];
}

// Some desktop builds put the scenes and built-in resources inside data.unity3d
// while leaving Managed, StreamingAssets and external stream files beside it.
static NSString *PreparePacked(NSString *source, NSString *loose) {
    try {
        aether::unity::UnpackPlayerData(Child(source, @"data.unity3d").fileSystemRepresentation, loose.fileSystemRepresentation);
    } catch (const std::exception &error) {
        return [NSString stringWithUTF8String:error.what()];
    }
    NSURL *root = [NSURL fileURLWithPath:source isDirectory:YES];
    __block NSError *failure = nil;
    NSDirectoryEnumerator *entries = [Files() enumeratorAtURL:root includingPropertiesForKeys:@[NSURLIsDirectoryKey]
        options:0 errorHandler:^BOOL(NSURL *url, NSError *error) { failure = error; return NO; }];
    for (NSURL *url in entries) {
        NSString *relative = [url.path substringFromIndex:root.path.length + 1];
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
#if !TARGET_OS_IPHONE
#include "../../unity_runtime/legacy_mac_import.inc"

static NSString *Helpers() { return Child(NSBundle.mainBundle.bundlePath, @"Contents/Helpers/AetherUnity"); }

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
        __block NSError *scanError = nil;
        NSDirectoryEnumerator *entries = [Files() enumeratorAtURL:base includingPropertiesForKeys:keys options:0
            errorHandler:^BOOL(NSURL *url, NSError *error) { scanError = error; return NO; }];
        for (NSURL *url in entries) {
            NSString *relative = [url.path substringFromIndex:base.path.length + 1];
            if (!record(url, sidecar ? Child(prefix,relative) : relative,failure)) return nil;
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

static NSString *PrepareLegacyData(NSString *source, BOOL move, NSString *temporary, NSString *version, NSString *profile) {
    NSError *error = nil;
    NSString *data = Child(temporary, @"Data");
    if (![Files() createDirectoryAtPath:temporary withIntermediateDirectories:YES attributes:nil error:&error] ||
        !(move ? [Files() moveItemAtPath:source toPath:data error:&error]
               : CopyImport(source, data, &error))) return error.localizedDescription;
#if TARGET_OS_IPHONE
    // The device player opens its platform shaders at Data/unity default resources.
    NSString *kit = Child(Child(Resources(), @"legacy"), version);
    NSString *defaults = @"unity default resources";
    NSString *target = Child(data, defaults);
    if (Exists(target) && ![Files() removeItemAtPath:target error:&error]) return error.localizedDescription;
    if (!CopyImport(Child(kit, defaults), target, &error)) return error.localizedDescription;
    // Windows player builds omit engine callbacks such as the iOS exception and notification handlers.
    NSString *engine = Child(kit, @"Managed");
    NSArray<NSString *> *modules = [Files() contentsOfDirectoryAtPath:engine error:&error];
    if (!modules) return error.localizedDescription;
    for (NSString *module in modules) {
        NSString *destination = Child(Child(data, @"Managed"), module);
        if (Exists(destination) && ![Files() removeItemAtPath:destination error:&error]) return error.localizedDescription;
        if (!CopyImport(Child(engine, module), destination, &error)) return error.localizedDescription;
    }
#else
    if (profile.length) {
        NSString *engine = Child(Child(Resources(), @"managed"), profile);
        NSArray<NSString *> *modules = [Files() contentsOfDirectoryAtPath:engine error:&error];
        if (!modules) return error.localizedDescription;
        for (NSString *module in modules) {
            NSString *destination = Child(Child(data, @"Managed"), module);
            if (Exists(destination) && ![Files() removeItemAtPath:destination error:&error]) return error.localizedDescription;
            if (!CopyImport(Child(engine, module), destination, &error)) return error.localizedDescription;
        }
        // Format 22 keeps the renderer list in the per-release BuildSettings type tree.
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
// This HybridCLR pack keeps one managed domain for the lifetime of the process.
static id<AURuntime> runtime;
static NSString *loadedImport;
static UIWindow *libraryWindow;
static AetherUnitySession *visibleSession;
static UIButton *returnButton;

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
        for (const char *alias : {"user32", "user32.dll", "kernel32", "kernel32.dll", "gdiplus", "gdiplus.dll", "libgdiplus"})
            map(alias, compat.fileSystemRepresentation);
        map("libc", "/usr/lib/libSystem.B.dylib");
        NSString *plugins = Child(data, @"Plugins");
        for (NSString *relative in [Files() enumeratorAtPath:plugins]) {
            if ([relative.pathExtension caseInsensitiveCompare:@"dll"] != NSOrderedSame) continue;
            NSError *error = nil;
            NSData *bytes = [NSData dataWithContentsOfFile:Child(plugins, relative) options:NSDataReadingMappedIfSafe error:&error];
            if (!bytes) { failure = error.localizedDescription; break; }
            if (aether::unity::HasMediaAdapterABI({static_cast<const char *>(bytes.bytes), bytes.length})) {
                NSString *file = relative.lastPathComponent;
                map(file.UTF8String, compat.fileSystemRepresentation);
                map(file.stringByDeletingPathExtension.UTF8String, compat.fileSystemRepresentation);
            }
        }
    }
    dlclose(handle);
    return failure;
}

static void ForwardLifecycle(NSString *name, SEL selector) {
    [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:NSOperationQueue.mainQueue
        usingBlock:^(NSNotification *note) {
            id<AUController> controller = runtime.appController;
            if (visibleSession && [controller respondsToSelector:selector]) {
                using Callback = void (*)(id, SEL, UIApplication *);
                reinterpret_cast<Callback>(objc_msgSend)(controller, selector, UIApplication.sharedApplication);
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
#if !TARGET_OS_IPHONE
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
    NSDictionary *legacy = script ? nil : catalog[version];
    self.legacySource = legacy ? source : nil;
    if (legacy) {
        packID = [NSString stringWithFormat:@"legacy-metal/5/%@/%@/%@/%@/%@", version, legacy[@"sdk"], legacy[@"compat"] ?: @"", legacy[@"importer"] ?: @"", legacy[@"drawing"] ?: @""];
    } else if (!script && [version isEqualToString:@"2022.3.62f3"]) {
        packID = [NSString stringWithContentsOfFile:Child(Resources(), @"pack-id") encoding:NSUTF8StringEncoding error:nil];
    }
    if (!packID.length) { [self fail:@"This Aether build has no matching Unity player."]; return; }
#if TARGET_OS_IPHONE
    if (legacy) {
        if (![legacy[@"backend"] isEqual:@"mono-interpreter"] || ![legacy[@"framework"] length]) {
            [self fail:@"The installed Unity player needs a matching scripting interpreter."]; return;
        }
        self.legacyFramework = legacy[@"framework"];
        packID = [packID stringByAppendingFormat:@"/%@/%@/%@", legacy[@"interpreter"], legacy[@"defaults"],
            [NSString stringWithContentsOfFile:Child(Resources(), @"pack-id") encoding:NSUTF8StringEncoding error:nil] ?: @""];
    }
    NSString *host = Child(Resources(), @"Data");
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
#if !TARGET_OS_IPHONE
        if (legacy[@"managed"]) sidecars = DesktopSidecars(source);
#endif
        NSString *key = ImportKey(source, packID, sidecars, &error);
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
            if (!problem && !self.cancelled && !Exists(Child(source, @"globalgamemanagers"))) {
                problem = PreparePacked(source, loose);
                input = loose;
            }
            if (!problem && !self.cancelled) {
#if TARGET_OS_IPHONE
                NSString *module = Child(NSBundle.mainBundle.privateFrameworksPath, @"AetherUnityImport.framework/AetherUnityImport");
                void *handle = dlopen(module.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
                using Import = int (*)(const char *, const char *, const char *, int);
                auto convert = handle ? reinterpret_cast<Import>(dlsym(handle, "EmuImportApple")) : nullptr;
                if (legacy) {
                    using LegacyImport = int (*)(const char *, char *, size_t);
                    auto shaders = handle ? reinterpret_cast<LegacyImport>(dlsym(handle, "EmuImportLegacyMetal")) : nullptr;
                    problem = shaders ? PrepareLegacyData(input, [input isEqualToString:loose], temporary, version, legacy[@"managed"])
                                      : @"The legacy Unity Metal importer could not be loaded.";
                    char reason[1024] = {};
                    if (!problem && shaders(Child(temporary, @"Data").fileSystemRepresentation, reason, sizeof(reason)))
                        problem = [NSString stringWithUTF8String:reason] ?: @"Could not convert legacy Unity shaders.";
                } else if (!convert) problem = @"The bundled AetherUnity importer could not be loaded.";
                else if (convert(input.fileSystemRepresentation, host.fileSystemRepresentation, temporary.fileSystemRepresentation, 9))
                    problem = @"AetherUnity could not import this game.";
                if (handle) dlclose(handle);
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
#if !TARGET_OS_IPHONE
            if (!script && !problem && !self.cancelled) {
                NSString *app = Child(temporary, @"Player.app");
                if (![Files() copyItemAtPath:hostApp toPath:app error:&error]) problem = error.localizedDescription;
                NSString *data = Child(app, @"Contents/Resources/Data");
                if (!problem && Exists(data) && ![Files() removeItemAtPath:data error:&error]) problem = error.localizedDescription;
                if (!problem && ![Files() moveItemAtPath:Child(temporary, @"Data") toPath:data error:&error]) problem = error.localizedDescription;
                if (!problem && legacy) problem = ConfigureLegacyMacApp(app);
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
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.cancelled) return;
            if (problem) [self fail:problem];
            else [self play:root];
        });
    });
}

- (void)play:(NSString *)directory {
#if TARGET_OS_IPHONE
    if (runtime && ![directory isEqual:loadedImport]) {
        [self fail:@"This Unity pack can resume its current game. Reopen Aether to start a different Unity game."];
        return;
    }
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive || ![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) libraryWindow = window;
    }
    if (!libraryWindow) libraryWindow = UIApplication.sharedApplication.keyWindow;
    if (!libraryWindow) { [self fail:@"Aether has no active window for the Unity player."]; return; }
    if (!runtime) {
        NSString *frameworkName = self.legacyFramework ?: @"UnityFramework";
        NSBundle *bundle = [NSBundle bundleWithPath:Child(NSBundle.mainBundle.privateFrameworksPath,
            [frameworkName stringByAppendingPathExtension:@"framework"])];
        NSError *error = nil;
        if (![bundle loadAndReturnError:&error]) { [self fail:error.localizedDescription]; return; }
        if (self.legacyFramework) {
            NSString *problem = MountPortableSaves(directory, self.saves, self.legacySource);
            if (!problem) problem = ConfigureLegacyInterpreter(directory);
            if (problem) { [self fail:problem]; return; }
        } else if (!InstallUnityPluginResolver(bundle)) { [self fail:@"The Unity native plugin adapter could not be loaded."]; return; }
        Class<AURuntime> cls = (Class<AURuntime>)bundle.principalClass;
        if (![cls respondsToSelector:@selector(getInstance)] || !(runtime = [cls getInstance])) {
            [self fail:@"The bundled Unity framework has no runtime entry point."]; return;
        }
        loadedImport = directory;
        setenv("EMU_APPLE_SAVE_ROOT", self.saves.fileSystemRepresentation, 1);
        setenv("EMU_APPLE_DATA_ROOT", directory.fileSystemRepresentation, 1);
        setenv("EMU_GAME_DATA", Child(directory, @"Data").fileSystemRepresentation, 1);
        NSData *data = [NSData dataWithContentsOfFile:Child(directory, @"display.json")];
        NSDictionary *display = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        NSNumber *aspect = display[@"aspect"];
        if (aspect.doubleValue < .2 || aspect.doubleValue > 5) aspect = @(16.0/9.0);
        setenv("EMU_APPLE_ASPECT", aspect.stringValue.UTF8String, 1);
        [runtime setExecuteHeader:&_mh_execute_header];
        if ([runtime respondsToSelector:@selector(setHostWindow:)]) [runtime setHostWindow:libraryWindow];
        static char name[] = "Aether";
        static char *arguments[] = {name, nullptr};
        [runtime runEmbeddedWithArgc:1 argv:arguments appLaunchOpts:nil];
        ForwardLifecycle(UIApplicationDidBecomeActiveNotification, @selector(applicationDidBecomeActive:));
        ForwardLifecycle(UIApplicationWillResignActiveNotification, @selector(applicationWillResignActive:));
        ForwardLifecycle(UIApplicationDidEnterBackgroundNotification, @selector(applicationDidEnterBackground:));
        ForwardLifecycle(UIApplicationWillEnterForegroundNotification, @selector(applicationWillEnterForeground:));
        ForwardLifecycle(UIApplicationDidReceiveMemoryWarningNotification, @selector(applicationDidReceiveMemoryWarning:));
    }
    visibleSession = self;
    [runtime pause:NO];
    [runtime showUnityWindow];
    UIWindow *window = runtime.appController.window;
    if (!window) { [self close]; [self fail:@"Unity could not present its player window."]; return; }
    returnButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [returnButton setTitle:@"‹ Aether" forState:UIControlStateNormal];
    [returnButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    returnButton.backgroundColor = [UIColor colorWithWhite:0 alpha:.65];
    returnButton.layer.cornerRadius = 8;
    returnButton.translatesAutoresizingMaskIntoConstraints = NO;
    [returnButton addTarget:self action:@selector(close) forControlEvents:UIControlEventTouchUpInside];
    [window addSubview:returnButton];
    [NSLayoutConstraint activateConstraints:@[
        [returnButton.leadingAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.leadingAnchor constant:8],
        [returnButton.topAnchor constraintEqualToAnchor:window.safeAreaLayoutGuide.topAnchor constant:4],
        [returnButton.widthAnchor constraintGreaterThanOrEqualToConstant:78],
        [returnButton.heightAnchor constraintGreaterThanOrEqualToConstant:44]]];
#else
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
    // Desktop Unity also resolves persistentDataPath and PlayerPrefs through
    // Core Foundation. Scope those lookups to this game's child process.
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
#endif
#if !TARGET_OS_IPHONE
    if (self.scriptData) return;
#endif
    self.state = @"running";
}

- (void)close {
    self.cancelled = YES;
#if TARGET_OS_IPHONE
    if (visibleSession == self) {
        [runtime pause:YES];
        [returnButton removeFromSuperview];
        returnButton = nil;
        [libraryWindow makeKeyAndVisible];
        visibleSession = nil;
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
        ClassDB::bind_method(D_METHOD("get_error"), &AetherUnityPlayer::get_error);
        ClassDB::bind_method(D_METHOD("close"), &AetherUnityPlayer::close);
    }
public:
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
#if !TARGET_OS_IPHONE
        auto catalog = [NSDictionary dictionaryWithContentsOfFile:Child(Resources(), @"il2cpp-players.plist")];
        for (NSString *version in [catalog.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *app = Child(Helpers(), catalog[version][@"player"]);
            if (Exists(Child(app, @"Contents/Frameworks/GameAssembly.dylib"))) result.push_back(String::utf8(version.UTF8String));
        }
#endif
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
        [session start:@(source.utf8().get_data()) version:@(version.utf8().get_data()) cache:@(cache.utf8().get_data()) saves:@(saves.utf8().get_data())];
    }
    String get_state() const {
#if !TARGET_OS_IPHONE
        if ([session.state isEqual:@"preparing"] && session.scriptReady && Exists(session.scriptReady)) return "running";
#endif
        return String::utf8(session.state.UTF8String ?: "closed");
    }
    String get_error() const { return String::utf8(session.failure.UTF8String ?: ""); }
    void close() { [session close]; session = nil; }
    ~AetherUnityPlayer() override { close(); }
};
void RegisterAetherUnityPlayer() { ClassDB::register_class<AetherUnityPlayer>(); }
}
