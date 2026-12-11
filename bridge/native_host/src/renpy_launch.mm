#include "aether/native_host/renpy_launch.h"

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/save_locations.h"
#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#if !TARGET_OS_IPHONE
#include "../../renpy_runtime/apple/renpy_appkit.h"
#endif
#include <cstring>

namespace {
namespace fs = std::filesystem;
using namespace aether::native_host;

NSURL *Resource(NSString *path) {
    return [NSBundle.mainBundle.resourceURL URLByAppendingPathComponent:path];
}

NSArray<NSString *> *HostScripts() {
    return @[@"embedded.py", @"host.py", @"overlay.rpy"];
}

char *Reply(NSDictionary *value) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    NSString *text = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    return text ? strdup(text.UTF8String) : nullptr;
}
}

bool aether_renpy_flutter_available() {
    NSFileManager *files = NSFileManager.defaultManager;
#if TARGET_OS_IPHONE
    for (NSString *name in @[@"AetherRenpy", @"MetalANGLE"]) {
        NSString *binary = [NSString stringWithFormat:@"%@.framework/%@", name, name];
        if (![files isReadableFileAtPath:[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:binary]]) return false;
    }
    for (NSString *path in @[@"renpy.py", @"AETHER_NATIVE_SDK.txt", @"lib/python3.12/encodings",
                             @"lib/python3.12/site-packages/greenlet/__init__.py"]) {
        if (![files isReadableFileAtPath:[Resource(@"renpy-runtime") URLByAppendingPathComponent:path].path]) return false;
    }
#else
    if (!aether_renpy_appkit_available(Resource(@"renpy-runtime").fileSystemRepresentation)) return false;
#endif
    if (![files isReadableFileAtPath:Resource(@"aetherkiri-runtime-cjk.otf").path]) return false;
    NSURL *scripts = Resource(@"renpy-host");
    for (NSString *file in HostScripts()) {
        if (![files isReadableFileAtPath:[scripts URLByAppendingPathComponent:file].path]) return false;
    }
    return true;
}

char *aether_renpy_prepare_launch(const char *game_root, const char *user_root, const char *managed_library) {
    @autoreleasepool {
        if (!game_root || !user_root) return nullptr;
        try {
            const LaunchCapabilities capabilities{{}, {}, aether_renpy_flutter_available() ?
                std::vector<std::string>{"renpy"} : std::vector<std::string>{}, false};
            const LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
            const auto route = ResolveLaunch(environment, {LaunchSource::Library, game_root});
            if (route.player != "renpy") return Reply(@{@"error": @"invalid_project"});
            if (route.host != LaunchHost::Dedicated) return Reply(@{@"error": @(LaunchReasonName(route.reason))});
            const auto root = fs::u8path(route.root);
            const auto game = root / fs::u8path(route.entry);
            const auto relative = fs::canonical(game).lexically_relative(fs::canonical(root));
            if (relative.empty() || *relative.begin() == ".." || !fs::is_directory(game))
                return Reply(@{@"error": @"invalid_project"});

            const auto saves = ResolveSaveLocations({root, fs::u8path(user_root), "renpy"});
            if (!saves.restore_error.empty() || !saves.for_restore.count("main"))
                return Reply(@{@"error": @"storage_unavailable"});
            const auto storage = saves.for_restore.at("main").root;
            const auto cache = PrepareRuntimeGameCache(user_root, game_root, managed_library);
            if (cache.empty()) return Reply(@{@"error": @"session_unavailable"});
            const auto parent = fs::u8path(cache) / "renpy";
            fs::create_directory(parent);
            if (fs::is_symlink(fs::symlink_status(parent))) return Reply(@{@"error": @"session_unavailable"});
            const auto session_path = parent / "session";
            if (fs::is_symlink(fs::symlink_status(session_path))) return Reply(@{@"error": @"session_unavailable"});
            fs::create_directory(session_path);
            NSURL *session = [NSURL fileURLWithFileSystemRepresentation:session_path.c_str() isDirectory:YES relativeToURL:nil];
            NSFileManager *files = NSFileManager.defaultManager;
            for (NSString *file in @[@"state.json", @"command.json", @"command.tmp"]) {
                NSURL *stale = [session URLByAppendingPathComponent:file];
                std::error_code ignored;
                fs::remove(fs::u8path(stale.fileSystemRepresentation), ignored);
                if (ignored) return Reply(@{@"error": @"session_unavailable"});
            }
            for (NSString *file in HostScripts()) {
                NSURL *source = [Resource(@"renpy-host") URLByAppendingPathComponent:file];
                NSData *contents = [NSData dataWithContentsOfURL:source];
                if (![contents writeToURL:[session URLByAppendingPathComponent:file]
                                  options:NSDataWritingAtomic error:nil])
                    return Reply(@{@"error": @"session_unavailable"});
            }

            NSURL *sdk = Resource(@"renpy-runtime");
            NSURL *manifest = [session URLByAppendingPathComponent:@"manifest.json"];
            const auto value = @{
                @"sdk": sdk.path, @"root": @(root.c_str()), @"game": @(game.c_str()), @"saves": @(storage.c_str()),
                @"ui_font": Resource(@"aetherkiri-runtime-cjk.otf").path, @"embedded": @YES,
                @"forward_input": @YES, @"parent_pid": @(NSProcessInfo.processInfo.processIdentifier)
            };
            NSData *json = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
            if (![json writeToURL:manifest options:NSDataWritingAtomic error:nil])
                return Reply(@{@"error": @"session_unavailable"});
            return Reply(@{@"sdk": sdk.path, @"manifest": manifest.path});
        } catch (...) {
            return Reply(@{@"error": @"session_unavailable"});
        }
    }
}
