#import "AetherNativePlayer.h"

#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "aether/native_host/apple_game_cover.h"
#include "aether/native_host/apple_game_text.h"
#include "aether/native_host/apple_save_transfer.h"
#include "aether/native_host/archive_import.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/minori_presentation.h"
#include "aether/native_host/runtime_audio.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/runtime_movies.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/save_exchange.h"
#include "aether/native_host/save_locations.h"

#include <algorithm>
#include <chrono>
#include <cstring>
#include <memory>
#include <vector>

namespace {

namespace routing = aether::native_host;
using Clock = std::chrono::steady_clock;

FlutterError *PlayerError(NSString *message) {
    return [FlutterError errorWithCode:@"runtime_player" message:message details:nil];
}

NSString *EngineError(engine_handle_t engine) {
    const char *message = engine_get_last_error(engine);
    if (message != nullptr && *message != '\0') {
        return [NSString stringWithUTF8String:message];
    }
    return @"The native game session could not continue.";
}

void Complete(FlutterResult reply, id value) {
    dispatch_async(dispatch_get_main_queue(), ^{ reply(value); });
}

id AccessShell(NSString *state) {
    NSError *error = nil;
    NSURL *directory = [NSFileManager.defaultManager URLForDirectory:NSApplicationSupportDirectory
                                                            inDomain:NSUserDomainMask
                                                   appropriateForURL:nil create:YES error:&error];
    if (directory) {
        NSURL *file = [directory URLByAppendingPathComponent:@"AstryxShell.json"];
        if (state) {
            if ([state writeToURL:file atomically:YES encoding:NSUTF8StringEncoding error:&error]) {
                return nil;
            }
        } else {
            NSString *contents = [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:&error];
            if (contents) return contents;
            if ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileReadNoSuchFileError) {
                return [NSUserDefaults.standardUserDefaults stringForKey:@"AstryxShell"];
            }
        }
    }
    return [FlutterError errorWithCode:@"shell_storage" message:error.localizedDescription details:nil];
}

// A selected folder outside the sandbox can be revisited on later launches.
class GameLocation {
public:
    explicit GameLocation(NSDictionary *arguments) {
        NSString *path = arguments[@"path"];
        NSString *savedBookmark = arguments[@"bookmark"];
        if (![path isKindOfClass:NSString.class] || path.length == 0) {
            return;
        }
        location_ = [NSURL fileURLWithPath:path];
        if (![savedBookmark isKindOfClass:NSString.class]) {
            return;
        }
        NSData *bookmark = [[NSData alloc] initWithBase64EncodedString:savedBookmark options:0];
        if (bookmark) {
            scoped_ = [NSURL URLByResolvingBookmarkData:bookmark
                      options:NSURLBookmarkResolutionWithSecurityScope | NSURLBookmarkResolutionWithoutUI
                      relativeToURL:nil bookmarkDataIsStale:nullptr error:nil];
            if ([scoped_ startAccessingSecurityScopedResource]) {
                location_ = scoped_;
            } else {
                scoped_ = nil;
            }
        }
    }

    ~GameLocation() {
        [scoped_ stopAccessingSecurityScopedResource];
    }

    GameLocation(const GameLocation &) = delete;
    GameLocation &operator=(const GameLocation &) = delete;
    NSURL *location() const { return location_; }

private:
    NSURL *location_ = nil;
    NSURL *scoped_ = nil;
};

routing::LaunchCapabilities GameLaunchCapabilities() {
    const auto &sessions = routing::RegisterProviders();
    routing::LaunchCapabilities capabilities{routing::RegisteredLaunchProviders(), sessions, {"tyranoscript"}, true};
    if (aether_renpy_flutter_available()) capabilities.dedicated_players.emplace_back("renpy");
    return capabilities;
}

routing::LaunchRoute ResolveGame(NSURL *location, NSDictionary *arguments) {
    routing::LaunchRequest request;
    request.path = location.fileSystemRepresentation;
    request.source = aether::game_detection::DiskFiles().FileExists(request.path)
        ? routing::LaunchSource::Direct : routing::LaunchSource::Library;
    request.host = routing::HostPreference::Native;
    NSString *launchFile = arguments[@"launchFile"];
    if ([launchFile isKindOfClass:NSString.class]) {
        request.selected_file = launchFile.UTF8String;
    }
    const auto capabilities = GameLaunchCapabilities();
    const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
    return routing::ResolveLaunch(environment, request);
}

NSDictionary *InspectGame(NSURL *location) {
    if (!location) return nil;
    const auto capabilities = GameLaunchCapabilities();
    const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
    const auto info = routing::InspectGameImport(environment, location.fileSystemRepresentation);
    if (!info) return nil;
    NSMutableArray<NSString *> *signals = [NSMutableArray array];
    for (const auto &signal : info->metadata.signals) {
        if (NSString *name = [NSString stringWithUTF8String:signal.c_str()]) {
            [signals addObject:name];
        }
    }
    NSString *title = [NSString stringWithUTF8String:info->title.c_str()];
    NSMutableDictionary *details = [@{
        @"title": title.length ? title : @"Game",
        @"runtime": [NSString stringWithUTF8String:info->metadata.engine.c_str()] ?: @"",
        @"metadataSignals": signals,
        @"canPlay": @(info->route.host == routing::LaunchHost::Native ||
                      info->route.host == routing::LaunchHost::Dedicated),
        @"routeReason": [NSString stringWithUTF8String:routing::LaunchReasonName(info->route.reason)] ?: @"",
    } mutableCopy];
    if (!info->launch_file.empty()) {
        details[@"launchFile"] = [NSString stringWithUTF8String:info->launch_file.c_str()];
    }
    return details;
}

NSURL *AppStorage() {
    NSURL *root = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                       inDomains:NSUserDomainMask].firstObject;
    return [root URLByAppendingPathComponent:@"Aether ONS Preview" isDirectory:YES];
}

NSURL *ManagedLibrary() {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"Games" isDirectory:YES];
}

NSURL *SaveArchiveURL(NSString *identifier, BOOL previous) {
    if (![identifier isKindOfClass:NSString.class]) return nil;
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:identifier];
    if (!uuid) return nil;
    NSURL *base = previous
        ? [AppStorage() URLByAppendingPathComponent:@"Save Backups" isDirectory:YES]
        : [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
            URLByAppendingPathComponent:@"Aether Save Exports" isDirectory:YES];
    NSURL *folder = [base URLByAppendingPathComponent:uuid.UUIDString isDirectory:YES];
    return [folder URLByAppendingPathComponent:@"Aether Saves.zip"];
}

void DiscardSaveArchive(NSURL *archive) {
    if (NSURL *directory = archive.URLByDeletingLastPathComponent) {
        [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    }
}

using CloudCompletion = void (^)(NSString *status, NSString *error);

void CloudSaveCompleted(void *userdata, const char *status, const char *error) {
    CloudCompletion completion = (__bridge_transfer CloudCompletion)userdata;
    completion(status ? [NSString stringWithUTF8String:status] : @"error",
               error ? [NSString stringWithUTF8String:error] : @"");
}

id SaveExchange(NSDictionary *arguments, BOOL restore) {
    NSString *title = arguments[@"title"];
    NSString *runtime = arguments[@"runtime"];
    NSString *launch = arguments[@"launchFile"];
    if (![title isKindOfClass:NSString.class] || ![runtime isKindOfClass:NSString.class]) {
        return [FlutterError errorWithCode:@"save_location_unavailable" message:nil details:nil];
    }
    if (![launch isKindOfClass:NSString.class]) launch = nil;

    GameLocation game(arguments);
    GameLocation source(@{
        @"path": arguments[@"archivePath"] ?: @"",
        @"bookmark": arguments[@"archiveBookmark"] ?: [NSNull null],
    });
    NSURL *gameURL = game.location();
    NSURL *sourceURL = source.location();
    if (!gameURL || (restore && !sourceURL)) {
        return [FlutterError errorWithCode:@"save_location_unavailable" message:nil details:nil];
    }

    NSString *identifier = NSUUID.UUID.UUIDString;
    NSURL *output = SaveArchiveURL(identifier, restore);
    NSError *coordinationError = nil;
    __block NSDictionary *report = nil;
    void (^exchange)(NSURL *, NSURL *) = ^(NSURL *gameLocation, NSURL *archive) {
        auto *json = aether_save_exchange(gameLocation.fileSystemRepresentation, AppStorage().fileSystemRepresentation,
                                          title.UTF8String, runtime.UTF8String, launch.UTF8String,
                                          archive.fileSystemRepresentation,
                                          restore ? output.fileSystemRepresentation : nullptr);
        if (!json) return;
        report = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
        aether_save_exchange_free(json);
    };
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    if (restore) {
        [coordinator coordinateReadingItemAtURL:sourceURL options:0 writingItemAtURL:gameURL options:0
                error:&coordinationError byAccessor:^(NSURL *readable, NSURL *writable) { exchange(writable, readable); }];
    } else {
        [coordinator coordinateReadingItemAtURL:gameURL options:0 error:&coordinationError
                byAccessor:^(NSURL *readable) { exchange(readable, output); }];
    }

    NSString *error = report[@"error"];
    if (!report || error.length) {
        if (!restore || ![report[@"backedUp"] boolValue]) {
            DiscardSaveArchive(output);
        }
        NSDictionary *details = restore && [report[@"backedUp"] boolValue] ? @{@"archiveId": identifier} : nil;
        return [FlutterError errorWithCode:error.length ? error : @"save_file_access"
                                   message:coordinationError.localizedDescription details:details];
    }
    NSMutableDictionary *result = [report mutableCopy];
    if (!restore || [report[@"backedUp"] boolValue]) {
        result[@"archiveId"] = identifier;
        result[@"archivePath"] = output.path;
    }
    return result;
}

NSDictionary<NSString *, NSString *> *LaunchDetails(const routing::LaunchRoute &route) {
    return @{
        @"runtime": [NSString stringWithUTF8String:route.runtime.c_str()] ?: @"",
        @"host": [NSString stringWithUTF8String:routing::LaunchHostName(route.host)] ?: @"",
        @"reason": [NSString stringWithUTF8String:routing::LaunchReasonName(route.reason)] ?: @"",
    };
}

FlutterError *RouteError(const routing::LaunchRoute &route) {
    return [FlutterError errorWithCode:@"runtime_player"
        message:[NSString stringWithFormat:@"The Flutter preview cannot play this game (%s: %s).",
            route.runtime.c_str(), routing::LaunchReasonName(route.reason)]
        details:LaunchDetails(route)];
}

} // namespace

@implementation AetherNativePlayer {
    __weak NSObject<FlutterTextureRegistry> *_textures;
    FlutterMethodChannel *_channel;
    int64_t _textureId;
    BOOL _terminating;

    // The serial queue owns playback state. EntisGLS needs AppKit's thread for SDL3.
    dispatch_queue_t _queue;
    dispatch_queue_t _coverQueue;
    dispatch_queue_t _shellQueue;
    dispatch_source_t _timer;
    std::unique_ptr<GameLocation> _folder;
    // Main owns the pointer. The serial worker borrows it until completion.
    aether_archive_job *_archiveJob;
    routing::RuntimeSession _session;
    std::unique_ptr<routing::RuntimeAudio> _audio;
    std::unique_ptr<routing::RuntimeMovies> _movies;
    std::unique_ptr<routing::MinoriPresentation> _presentation;
    std::string _runtime;
    Clock::time_point _lastTick;
    Clock::time_point _startupDeadline;
    BOOL _active;
    BOOL _pausedByUser;
    BOOL _started;
    BOOL _presentingMovie;
    uint64_t _serial;
    uint64_t _sessionGeneration;

    uint32_t _width;
    uint32_t _height;
    CVPixelBufferPoolRef _pool;
    std::vector<uint8_t> _rgba;

    // Flutter acquires its own reference on the raster thread.
    NSLock *_frameLock;
    CVPixelBufferRef _frame;
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    [self registerPlayerWithRegistrar:registrar];
}

+ (instancetype)registerPlayerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    AetherNativePlayer *player = [[AetherNativePlayer alloc] init];
    NSObject<FlutterTextureRegistry> *textures = registrar.textures;
    player->_textures = textures;
    player->_channel = [FlutterMethodChannel methodChannelWithName:@"aether/runtime_player"
                                                   binaryMessenger:registrar.messenger];
    player->_queue = dispatch_queue_create("org.github.krkr2.runtime-player", DISPATCH_QUEUE_SERIAL);
    player->_coverQueue = dispatch_queue_create("org.github.krkr2.game-cover", DISPATCH_QUEUE_SERIAL);
    player->_shellQueue = dispatch_queue_create("org.github.krkr2.flutter.shell", DISPATCH_QUEUE_SERIAL);
    player->_frameLock = [[NSLock alloc] init];
    player->_active = YES;
    [registrar addMethodCallDelegate:player channel:player->_channel];

    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    [notifications addObserver:player selector:@selector(activityChanged:)
                           name:NSApplicationDidBecomeActiveNotification object:NSApp];
    [notifications addObserver:player selector:@selector(activityChanged:)
                           name:NSApplicationDidResignActiveNotification object:NSApp];
    return player;
}

- (CVPixelBufferRef)copyPixelBuffer {
    [_frameLock lock];
    CVPixelBufferRef frame = _frame ? CVPixelBufferRetain(_frame) : nullptr;
    [_frameLock unlock];
    return frame;
}

// Takes ownership of frame.
- (void)publishFrame:(CVPixelBufferRef)frame {
    [_frameLock lock];
    CVPixelBufferRef previous = _frame;
    _frame = frame;
    [_frameLock unlock];
    if (previous) {
        CVPixelBufferRelease(previous);
    }
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
    if ([call.method isEqualToString:@"appVersion"]) {
        NSString *version = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        NSString *build = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
        result(version.length && build.length ? [NSString stringWithFormat:@"%@ (%@)", version, build] : version);
    } else if ([call.method isEqualToString:@"loadShell"] || [call.method isEqualToString:@"saveShell"]) {
        const BOOL reading = [call.method isEqualToString:@"loadShell"];
        NSString *state = [call.arguments isKindOfClass:NSString.class] ? call.arguments : nil;
        if (!reading && !state) {
            result([FlutterError errorWithCode:@"invalid_settings" message:nil details:nil]);
            return;
        }
        dispatch_async(_shellQueue, ^{ Complete(result, AccessShell(reading ? nil : state)); });
    } else if ([call.method isEqualToString:@"exportDiagnostics"]) {
        NSString *report = [call.arguments isKindOfClass:NSString.class] ? call.arguments : nil;
        NSData *data = [report dataUsingEncoding:NSUTF8StringEncoding];
        if (!data.length || data.length > 256 * 1024) {
            result([FlutterError errorWithCode:@"invalid_diagnostics" message:nil details:nil]);
            return;
        }
        [self presentExport:@"Aether-Diagnostics.json" type:UTTypeJSON
            title:NSLocalizedString(@"Export Diagnostics", nil)
            read:^NSData *(NSError **error) { return data; } result:result];
    } else if ([call.method isEqualToString:@"openExternalUrl"]) {
        NSString *value = [call.arguments isKindOfClass:NSString.class] ? call.arguments : nil;
        NSURL *url = value ? [NSURL URLWithString:value] : nil;
        result(@([url.scheme isEqualToString:@"https"] && url.host.length > 0 &&
                 [NSWorkspace.sharedWorkspace openURL:url]));
    } else if ([call.method isEqualToString:@"cacheUsage"] || [call.method isEqualToString:@"clearRuntimeCache"] ||
               [call.method isEqualToString:@"gameCacheUsage"] || [call.method isEqualToString:@"clearGameCache"]) {
        const BOOL gameCache = [call.method isEqualToString:@"gameCacheUsage"] ||
                               [call.method isEqualToString:@"clearGameCache"];
        const BOOL clear = [call.method isEqualToString:@"clearRuntimeCache"] ||
                           [call.method isEqualToString:@"clearGameCache"];
        NSDictionary *arguments = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : nil;
        dispatch_async(_queue, ^{
            if (self->_session.handle()) {
                Complete(result, [FlutterError errorWithCode:@"cache_busy" message:nil details:nil]);
                return;
            }
            NSURL *storage = AppStorage();
            int64_t bytes = 0;
            bool success;
            if (gameCache) {
                GameLocation game(arguments);
                const char *path = game.location().fileSystemRepresentation;
                NSURL *library = ManagedLibrary();
                success = clear ? aether_runtime_cache_clear_game(storage.fileSystemRepresentation, path, library.fileSystemRepresentation)
                                : aether_runtime_cache_measure_game(storage.fileSystemRepresentation, path, library.fileSystemRepresentation, &bytes);
            } else {
                success = clear ? aether_runtime_cache_clear(storage.fileSystemRepresentation)
                                : aether_runtime_cache_measure(storage.fileSystemRepresentation, &bytes);
            }
            if (success) {
                Complete(result, @(bytes));
            } else {
                Complete(result, [FlutterError errorWithCode:@"cache_file_access" message:nil details:nil]);
            }
        });
    } else if ([call.method isEqualToString:@"nativeSessions"]) {
        dispatch_async(_queue, ^{
            NSMutableArray<NSString *> *sessions = [NSMutableArray array];
            for (const auto &id : routing::RegisterProviders()) {
                if (NSString *name = [NSString stringWithUTF8String:id.c_str()]) {
                    [sessions addObject:name];
                }
            }
            Complete(result, sessions);
        });
    } else if (([call.method isEqualToString:@"createSaveArchive"] ||
                [call.method isEqualToString:@"restoreSaveArchive"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        const BOOL restore = [call.method isEqualToString:@"restoreSaveArchive"];
        NSDictionary *arguments = call.arguments;
        dispatch_async(_queue, ^{
            if (self->_session.handle()) {
                Complete(result, [FlutterError errorWithCode:@"save_busy" message:nil details:nil]);
                return;
            }
            Complete(result, SaveExchange(arguments, restore));
        });
    } else if ([call.method isEqualToString:@"presentSaveArchive"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self presentSaveArchive:call.arguments result:result];
    } else if (([call.method isEqualToString:@"uploadSaveArchiveToICloud"] ||
                [call.method isEqualToString:@"downloadSaveArchiveFromICloud"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self cloudSaveArchive:call.arguments upload:[call.method isEqualToString:@"uploadSaveArchiveToICloud"]
                        result:result];
    } else if ([call.method isEqualToString:@"discardSaveExport"]) {
        NSURL *archive = SaveArchiveURL(call.arguments, NO);
        DiscardSaveArchive(archive);
        result(nil);
    } else if ([call.method isEqualToString:@"chooseFolder"] ||
               [call.method isEqualToString:@"chooseArchive"] ||
               [call.method isEqualToString:@"chooseLaunchFile"] ||
               [call.method isEqualToString:@"chooseCover"] ||
               [call.method isEqualToString:@"chooseGameFont"] ||
               [call.method isEqualToString:@"chooseSaveArchive"]) {
        const BOOL archive = [call.method isEqualToString:@"chooseArchive"];
        const BOOL launchFile = [call.method isEqualToString:@"chooseLaunchFile"];
        const BOOL cover = [call.method isEqualToString:@"chooseCover"];
        const BOOL font = [call.method isEqualToString:@"chooseGameFont"];
        const BOOL save = [call.method isEqualToString:@"chooseSaveArchive"];
        NSDictionary *arguments = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : @{};
        auto folder = std::make_shared<GameLocation>(arguments);
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.title = launchFile ? NSLocalizedString(@"Choose Launch File", nil) : NSLocalizedString(@"Import", nil);
        if (cover) panel.title = NSLocalizedString(@"Choose Cover", nil);
        if (font) panel.title = NSLocalizedString(@"Choose Game Font", nil);
        if (save) {
            panel.title = NSLocalizedString(@"Choose Save Backup", nil);
            panel.allowedContentTypes = @[UTTypeZIP];
        }
        panel.canChooseDirectories = !archive && !launchFile && !cover && !font && !save;
        panel.canChooseFiles = !panel.canChooseDirectories;
        if (launchFile) {
            panel.directoryURL = folder->location();
            panel.showsHiddenFiles = YES;
            NSMutableArray<UTType *> *types = [NSMutableArray array];
            for (NSString *extension in @[@"exe", @"xp3", @"hcb"]) {
                if (UTType *type = [UTType typeWithFilenameExtension:extension]) [types addObject:type];
            }
            panel.allowedContentTypes = types;
        } else if (cover) {
            panel.directoryURL = folder->location();
            panel.allowedContentTypes = @[UTTypePNG, UTTypeJPEG, UTTypeWebP];
        } else if (font) {
            panel.directoryURL = folder->location();
            NSMutableArray<UTType *> *types = [NSMutableArray array];
            for (NSString *extension in @[@"ttf", @"otf"]) {
                if (UTType *type = [UTType typeWithFilenameExtension:extension]) [types addObject:type];
            }
            panel.allowedContentTypes = types;
        }
        panel.allowsMultipleSelection = NO;
        void (^complete)(NSModalResponse) = ^(NSModalResponse response) {
            NSURL *location = response == NSModalResponseOK ? panel.URL : nil;
            if (!location) {
                result(nil);
                return;
            }
            // Keep access to the folder until the picker has closed.
            (void)folder;
            if (launchFile) {
                result(location.path);
                return;
            }
            NSError *error = nil;
            NSData *bookmark = [location bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope
                            includingResourceValuesForKeys:nil relativeToURL:nil error:&error];
            [location stopAccessingSecurityScopedResource];
            NSString *path = location.path;
            if (!bookmark || !path) {
                result(PlayerError(error.localizedDescription ?: @"Could not save access to the selected item."));
                return;
            }
            result(@{@"path": path, @"bookmark": [bookmark base64EncodedStringWithOptions:0]});
        };
        if (NSWindow *window = NSApp.keyWindow) {
            [panel beginSheetModalForWindow:window completionHandler:complete];
        } else {
            [panel beginWithCompletionHandler:complete];
        }
    } else if (([call.method isEqualToString:@"gameTextSettings"] ||
                [call.method isEqualToString:@"setGameEncoding"] ||
                [call.method isEqualToString:@"importGameFont"] ||
                [call.method isEqualToString:@"resetGameFont"] ||
                [call.method isEqualToString:@"gameFontPreview"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        NSString *method = call.method;
        dispatch_async(_coverQueue, ^{
            GameLocation game(arguments);
            GameLocation font(@{
                @"path": arguments[@"sourcePath"] ?: @"",
                @"bookmark": arguments[@"sourceBookmark"] ?: [NSNull null],
            });
            NSURL *root = game.location();
            NSString *encoding = arguments[@"encoding"];
            const char *value = [method isEqualToString:@"importGameFont"]
                ? font.location().fileSystemRepresentation
                : ([encoding isKindOfClass:NSString.class] ? encoding.UTF8String : nullptr);
            if (!root) {
                Complete(result, [FlutterError errorWithCode:@"text_file_access" message:nil details:nil]);
                return;
            }
            const auto json = routing::AppleGameText(root.fileSystemRepresentation, method.UTF8String, value ?: "");
            NSData *data = [NSData dataWithBytes:json.data() length:json.size()];
            NSDictionary *reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if (!reply || reply[@"error"]) {
                Complete(result, [FlutterError errorWithCode:reply[@"error"] ?: @"text_file_access" message:nil details:nil]);
            } else if ([method isEqualToString:@"gameFontPreview"]) {
                NSString *path = reply[@"path"];
                NSData *fontData = path ? [NSData dataWithContentsOfFile:path] : nil;
                if (fontData.length == 0 || fontData.length > 32u * 1024u * 1024u) {
                    Complete(result, [FlutterError errorWithCode:@"text_font_missing" message:nil details:nil]);
                } else {
                    Complete(result, [FlutterStandardTypedData typedDataWithBytes:fontData]);
                }
            } else {
                Complete(result, reply);
            }
        });
    } else if (([call.method isEqualToString:@"coverPreview"] ||
                [call.method isEqualToString:@"saveCover"] ||
                [call.method isEqualToString:@"saveCoverImage"] ||
                [call.method isEqualToString:@"clearCover"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        const BOOL preview = [call.method isEqualToString:@"coverPreview"];
        const BOOL clear = [call.method isEqualToString:@"clearCover"];
        const BOOL networkImage = [call.method isEqualToString:@"saveCoverImage"];
        NSDictionary *arguments = call.arguments;
        dispatch_async(_coverQueue, ^{
            GameLocation game(arguments);
            NSURL *root = game.location();
            if (!root) {
                Complete(result, PlayerError(@"Choose a readable game folder."));
                return;
            }
            if (preview) {
                const auto png = routing::AppleGameCoverPreview(root.fileSystemRepresentation,
                    [arguments[@"small"] isEqual:@"1"]);
                Complete(result, png.empty() ? nil : [FlutterStandardTypedData typedDataWithBytes:
                    [NSData dataWithBytes:png.data() length:png.size()]]);
                return;
            }
            routing::GameCoverStatus status;
            if (clear) {
                status = routing::ClearGameCover(root.fileSystemRepresentation);
            } else if (networkImage) {
                FlutterStandardTypedData *image = arguments[@"imageData"];
                NSString *vndbId = arguments[@"vndbId"];
                if (![image isKindOfClass:FlutterStandardTypedData.class] ||
                    ![vndbId isKindOfClass:NSString.class] || image.data.length == 0) {
                    status = routing::GameCoverStatus::InvalidImage;
                } else {
                    NSData *data = image.data;
                    status = routing::StoreAppleCoverImage(root.fileSystemRepresentation,
                        {static_cast<const char *>(data.bytes), data.length}, "vndb", vndbId.UTF8String);
                }
            } else {
                GameLocation image(@{
                    @"path": arguments[@"sourcePath"] ?: @"",
                    @"bookmark": arguments[@"sourceBookmark"] ?: [NSNull null],
                });
                const auto png = routing::ReadAppleCoverImage(image.location().fileSystemRepresentation ?: "");
                status = png.empty() ? routing::GameCoverStatus::InvalidImage :
                    routing::StoreAppleGameCover(root.fileSystemRepresentation,
                        {reinterpret_cast<const char *>(png.data()), png.size()});
            }
            if (status == routing::GameCoverStatus::Ok) {
                Complete(result, nil);
            } else {
                NSString *code = [NSString stringWithUTF8String:routing::GameCoverStatusName(status)] ?: @"cover_file_error";
                Complete(result, [FlutterError errorWithCode:code message:nil details:nil]);
            }
        });
    } else if (([call.method isEqualToString:@"launchFileOptions"] ||
                [call.method isEqualToString:@"validateLaunchFile"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        const BOOL validate = [call.method isEqualToString:@"validateLaunchFile"];
        dispatch_async(_queue, ^{
            GameLocation selection(arguments);
            NSURL *root = selection.location();
            if (!root) {
                Complete(result, PlayerError(@"Choose a readable game folder."));
                return;
            }
            const auto &files = aether::game_detection::DiskFiles();
            if (!validate) {
                const auto capabilities = GameLaunchCapabilities();
                const routing::LaunchEnvironment environment{files, capabilities, {}, {}, {}};
                const auto options = routing::GameLaunchFileOptions(environment, root.fileSystemRepresentation);
                NSMutableArray<NSString *> *suggestions = [NSMutableArray array];
                for (const auto &entry : options.suggestions) {
                    if (NSString *name = [NSString stringWithUTF8String:entry.c_str()]) [suggestions addObject:name];
                }
                Complete(result, @{@"canSelect": @(options.can_select), @"suggestions": suggestions});
                return;
            }
            NSString *path = arguments[@"selectedPath"];
            NSString *suggestion = arguments[@"suggestion"];
            if ([suggestion isKindOfClass:NSString.class]) path = [root URLByAppendingPathComponent:suggestion].path;
            if (![path isKindOfClass:NSString.class]) {
                Complete(result, PlayerError(@"Choose a launch file."));
                return;
            }
            const auto validated = routing::ValidateGameLaunchFile(files, root.fileSystemRepresentation,
                                                                    path.fileSystemRepresentation);
            Complete(result, @{
                @"reason": [NSString stringWithUTF8String:routing::LaunchReasonName(validated.reason)] ?: @"",
                @"launchFile": [NSString stringWithUTF8String:validated.relative.c_str()] ?: @"",
            });
        });
    } else if ([call.method isEqualToString:@"inspect"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        dispatch_async(_queue, ^{
            GameLocation selection(arguments);
            NSDictionary *details = InspectGame(selection.location());
            Complete(result, details ?: PlayerError(@"Choose a readable game folder or file."));
        });
    } else if (([call.method isEqualToString:@"inspectArchive"] || [call.method isEqualToString:@"extractArchive"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self processArchive:call.arguments extract:[call.method isEqualToString:@"extractArchive"] result:result];
    } else if ([call.method isEqualToString:@"archiveProgress"]) {
        result(@(aether_archive_job_progress(_archiveJob)));
    } else if ([call.method isEqualToString:@"cancelArchive"]) {
        aether_archive_job_cancel(_archiveJob);
        result(nil);
    } else if ([call.method isEqualToString:@"open"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        if (_terminating) {
            result(PlayerError(@"The app is closing."));
            return;
        }
        NSDictionary *arguments = call.arguments;
        if (_textureId == 0) {
            _textureId = [_textures registerTexture:self];
            if (_textureId == 0) {
                result(PlayerError(@"Could not register the game texture."));
                return;
            }
        }
        dispatch_async(_queue, ^{ [self open:arguments result:result]; });
    } else if ([call.method isEqualToString:@"close"]) {
        dispatch_async(_queue, ^{
            [self closeSession];
            Complete(result, nil);
        });
    } else if ([call.method isEqualToString:@"setPaused"] &&
               [call.arguments isKindOfClass:NSNumber.class]) {
        const BOOL paused = [call.arguments boolValue];
        dispatch_async(_queue, ^{
            if (!self->_started) {
                Complete(result, PlayerError(@"The game has not finished starting."));
                return;
            }
            const BOOL wasPaused = [self isPaused];
            self->_pausedByUser = paused;
            if (![self updatePauseFrom:wasPaused]) {
                self->_pausedByUser = !paused;
                Complete(result, PlayerError(EngineError(self->_session.handle())));
                return;
            }
            Complete(result, nil);
        });
    } else if ([call.method isEqualToString:@"input"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *input = call.arguments;
        dispatch_async(_queue, ^{
            [self sendInput:input];
            Complete(result, nil);
        });
    } else {
        result(FlutterMethodNotImplemented);
    }
}

- (void)cloudSaveArchive:(NSDictionary *)arguments upload:(BOOL)upload result:(FlutterResult)result {
    NSString *title = arguments[@"title"];
    NSString *identifier = upload ? arguments[@"archiveId"] : NSUUID.UUID.UUIDString;
    NSURL *archive = SaveArchiveURL(identifier, NO);
    NSString *path = archive.path;
    NSFileManager *files = NSFileManager.defaultManager;
    if (![title isKindOfClass:NSString.class] || !path || (upload && ![files fileExistsAtPath:path])) {
        result([FlutterError errorWithCode:@"save_file_access" message:nil details:nil]);
        return;
    }
    if (!upload) {
        NSError *error = nil;
        NSURL *parent = archive.URLByDeletingLastPathComponent;
        if (!parent || ![files createDirectoryAtURL:parent withIntermediateDirectories:YES attributes:nil error:&error]) {
            result([FlutterError errorWithCode:@"write_failed" message:error.localizedDescription details:nil]);
            return;
        }
    }
    CloudCompletion completion = ^(NSString *status, NSString *error) {
        if ([status isEqualToString:@"uploaded"]) {
            result(@YES);
        } else if ([status isEqualToString:@"downloaded"]) {
            result(@{@"archiveId": identifier, @"archivePath": path});
        } else {
            if (!upload) DiscardSaveArchive(archive);
            if ([status isEqualToString:@"cancelled"]) {
                result(nil);
            } else {
                NSString *code = !status || [status isEqualToString:@"error"] ? @"cloud_transfer_failed" : status;
                result([FlutterError errorWithCode:code message:error.length ? error : nil details:nil]);
            }
        }
    };
    auto *context = (__bridge_retained void *)completion;
    NSString *picker = NSLocalizedString(@"Choose an iCloud Drive saves folder", nil);
    if (!aether_save_cloud_begin(upload, path.UTF8String, title.UTF8String, picker.UTF8String,
                                context, CloudSaveCompleted)) {
        CFBridgingRelease(context);
        if (!upload) DiscardSaveArchive(archive);
        result([FlutterError errorWithCode:@"save_busy" message:nil details:nil]);
    }
}

- (void)presentSaveArchive:(NSDictionary *)arguments result:(FlutterResult)result {
    NSURL *source = SaveArchiveURL(arguments[@"archiveId"], [arguments[@"previous"] isEqual:@YES]);
    NSString *path = source.path;
    if (!path || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        result([FlutterError errorWithCode:@"save_file_access" message:nil details:nil]);
        return;
    }
    [self presentExport:path.lastPathComponent type:UTTypeZIP
        title:NSLocalizedString(@"Export Save Backup", nil)
        read:^NSData *(NSError **error) {
            return [NSData dataWithContentsOfURL:source options:NSDataReadingMappedIfSafe error:error];
        } result:result];
}

- (void)presentExport:(NSString *)name type:(UTType *)type title:(NSString *)title
                 read:(NSData *(^)(NSError **))read result:(FlutterResult)result {
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.allowedContentTypes = @[type];
    panel.nameFieldStringValue = name;
    panel.title = title;
    void (^finish)(NSModalResponse) = ^(NSModalResponse response) {
        NSURL *target = response == NSModalResponseOK ? panel.URL : nil;
        if (!target) {
            result(@NO);
            return;
        }
        dispatch_async(self->_queue, ^{
            NSError *coordinationError = nil;
            __block NSError *transferError = nil;
            NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
            [coordinator coordinateWritingItemAtURL:target options:NSFileCoordinatorWritingForReplacing
                    error:&coordinationError byAccessor:^(NSURL *destination) {
                NSData *bytes = read(&transferError);
                if (bytes) [bytes writeToURL:destination options:NSDataWritingAtomic error:&transferError];
            }];
            [target stopAccessingSecurityScopedResource];
            NSError *error = transferError ?: coordinationError;
            Complete(result, error ? [FlutterError errorWithCode:@"write_failed"
                                                 message:error.localizedDescription details:nil] : @YES);
        });
    };
    if (NSWindow *window = NSApp.keyWindow) [panel beginSheetModalForWindow:window completionHandler:finish];
    else [panel beginWithCompletionHandler:finish];
}

- (void)processArchive:(NSDictionary *)arguments extract:(BOOL)extract result:(FlutterResult)result {
    if (_archiveJob) {
        result(PlayerError(@"An archive import is already running."));
        return;
    }
    auto *job = aether_archive_job_create();
    if (!job) {
        result(PlayerError(@"Could not start archive import."));
        return;
    }
    _archiveJob = job;
    dispatch_async(_queue, ^{
        GameLocation selection(arguments);
        const char *path = selection.location().fileSystemRepresentation;
        NSString *password = arguments[@"password"];
        const char *secret = [password isKindOfClass:NSString.class] ? password.UTF8String : nullptr;
        char *json;
        if (extract) {
            json = aether_archive_job_extract(job, path, ManagedLibrary().fileSystemRepresentation, secret);
        } else {
            json = aether_archive_job_inspect(job, path, secret);
        }
        id details = nil;
        if (json) {
            NSData *data = [NSData dataWithBytes:json length:std::strlen(json)];
            details = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            aether_archive_free_result(json);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_archiveJob = nullptr;
            aether_archive_job_destroy(job);
            result(details ?: PlayerError(@"Could not read the selected archive."));
        });
    });
}

- (void)open:(NSDictionary *)arguments result:(FlutterResult)result {
    [self closeSession];
    auto folder = std::make_unique<GameLocation>(arguments);
    NSURL *location = folder->location();
    const auto &disk = aether::game_detection::DiskFiles();
    if (!location || (!disk.DirectoryExists(location.fileSystemRepresentation)
                      && !disk.FileExists(location.fileSystemRepresentation))) {
        Complete(result, PlayerError(@"The game location is unavailable. Import it again to renew access."));
        return;
    }
    const auto route = ResolveGame(location, arguments);
    NSLog(@"Aether launch runtime=%s host=%s reason=%s", route.runtime.c_str(),
          routing::LaunchHostName(route.host), routing::LaunchReasonName(route.reason));
    if (route.host != routing::LaunchHost::Native) {
        Complete(result, RouteError(route));
        return;
    }

    NSURL *appStorage = AppStorage();
    const auto cache = routing::PrepareRuntimeGameCache(appStorage.fileSystemRepresentation,
        location.fileSystemRepresentation, ManagedLibrary().fileSystemRepresentation);
    if (cache.empty()) {
        Complete(result, PlayerError(@"The game cache is unavailable."));
        return;
    }
    NSURL *storage = appStorage;
    if (const auto local = routing::LocalGameWritablePath(route); !local.empty()) {
        storage = [NSURL fileURLWithFileSystemRepresentation:local.c_str()
                                                isDirectory:YES relativeToURL:nil];
    }
    std::string wa2Flags;
    if (route.runtime == "wa2") {
        wa2Flags = routing::PrepareWa2SystemFlags(std::filesystem::u8path(route.root),
            std::filesystem::u8path(appStorage.fileSystemRepresentation)).u8string();
        if (wa2Flags.empty()) {
            Complete(result, PlayerError(@"Could not prepare the WA2 system flags directory."));
            return;
        }
    }
    NSString *storagePath = storage.path;
    NSString *font = [NSBundle.mainBundle pathForResource:@"aetherkiri-runtime-cjk" ofType:@"otf"];
    if (font.length == 0) {
        Complete(result, PlayerError(@"The bundled runtime font is missing."));
        return;
    }

    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = storagePath.UTF8String;
    description.cache_path_utf8 = cache.c_str();
    if (_session.Create(description) != ENGINE_RESULT_OK) {
        Complete(result, PlayerError(EngineError(nullptr)));
        return;
    }

    auto engine = _session.handle();
    engine_option_t runtime{};
    runtime.key_utf8 = "runtime";
    runtime.value_utf8 = route.engine_option.c_str();
    engine_option_t defaultFont{};
    defaultFont.key_utf8 = route.runtime == "wa2" ? "wa2.font_path" : "default_font";
    defaultFont.value_utf8 = font.UTF8String;
    const engine_option_t flags{"wa2.system_flags_dir", wa2Flags.c_str()};
    if (engine_set_option(engine, &runtime) != ENGINE_RESULT_OK ||
        engine_set_option(engine, &defaultFont) != ENGINE_RESULT_OK ||
        (!wa2Flags.empty() && engine_set_option(engine, &flags) != ENGINE_RESULT_OK) ||
        (route.runtime == "rfvp" && routing::ConfigureRfvpLaunch(engine,
            disk.DirectoryExists(location.fileSystemRepresentation) ? location.fileSystemRepresentation : route.root.c_str()) != ENGINE_RESULT_OK) ||
        engine_open_game_async(engine, route.entry.c_str(),
                               route.startup_script.empty() ? nullptr : route.startup_script.c_str()) != ENGINE_RESULT_OK) {
        FlutterError *failure = [FlutterError errorWithCode:@"runtime_player"
            message:EngineError(engine) details:LaunchDetails(route)];
        [self closeSession];
        Complete(result, failure);
        return;
    }

    _folder = std::move(folder);
    _runtime = route.runtime;
    _lastTick = Clock::now();
    _startupDeadline = _lastTick + std::chrono::seconds(30);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 60, NSEC_PER_MSEC);
    __weak AetherNativePlayer *player = self;
    dispatch_source_set_event_handler(_timer, ^{ [player tick]; });
    NSMutableDictionary *opened = [@{
        @"textureId": @(_textureId), @"route": LaunchDetails(route), @"session": @(_sessionGeneration),
    } mutableCopy];
    if (_runtime == "minori") opened[@"overlayFontPath"] = font;
    Complete(result, opened);
    dispatch_resume(_timer);
}

- (BOOL)needsMainThread {
    return _runtime == "entisgls" && !NSThread.isMainThread;
}

- (void)closeSession {
    if ([self needsMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self closeSession]; });
        return;
    }
    ++_sessionGeneration;
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    _movies.reset();
    _audio.reset();
    _presentation.reset();
    if (_started && [self isPaused]) {
        engine_resume(_session.handle());
    }
    _session.Close();
    _folder.reset();
    [self publishFrame:nullptr];
    if (_pool) {
        CVPixelBufferPoolRelease(_pool);
        _pool = nullptr;
    }
    _rgba = std::vector<uint8_t>();
    _runtime.clear();
    _started = NO;
    _presentingMovie = NO;
    _pausedByUser = NO;
    _serial = 0;
    _width = 0;
    _height = 0;
}

- (void)failSession:(NSString *)message {
    NSLog(@"Aether session ended: %@", message);
    NSString *failure = message;
    if (message && routing::RuntimeRequestedExit(message.UTF8String)) failure = nil;
    [self closeSession];
    dispatch_async(dispatch_get_main_queue(), ^{ [self->_channel invokeMethod:@"ended" arguments:failure]; });
}

- (BOOL)isPaused {
    return !_active || _pausedByUser;
}

- (BOOL)updatePauseFrom:(BOOL)wasPaused {
    if ([self needsMainThread]) {
        __block BOOL updated;
        dispatch_sync(dispatch_get_main_queue(), ^{ updated = [self updatePauseFrom:wasPaused]; });
        return updated;
    }
    if (!_started || wasPaused == [self isPaused]) {
        return YES;
    }
    _lastTick = Clock::now();
    const auto engine = _session.handle();
    const BOOL paused = [self isPaused];
    if ((paused ? engine_pause(engine) : engine_resume(engine)) != ENGINE_RESULT_OK) return NO;
    if (_audio) _audio->SetPaused(paused);
    if (_movies) _movies->SetPaused(paused);
    return YES;
}

- (void)activityChanged:(NSNotification *)notification {
    const BOOL active = [notification.name isEqualToString:NSApplicationDidBecomeActiveNotification];
    dispatch_async(_queue, ^{
        const BOOL wasPaused = [self isPaused];
        self->_active = active;
        [self updatePauseFrom:wasPaused];
    });
}

- (void)finishPlayback:(void (^)(void))completed {
    _terminating = YES;
    dispatch_async(_queue, ^{
        [self closeSession];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_textureId != 0) {
                [self->_textures unregisterTexture:self->_textureId];
                self->_textureId = 0;
            }
            completed();
        });
    });
}

- (void)sendInput:(NSDictionary *)input {
    if ([self needsMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self sendInput:input]; });
        return;
    }
    if (!_started) {
        return;
    }
    engine_input_event_t event{};
    event.struct_size = sizeof(event);
    event.type = [input[@"type"] unsignedIntValue];
    if ([self isPaused] && event.type != ENGINE_INPUT_EVENT_KEY_UP &&
        event.type != ENGINE_INPUT_EVENT_POINTER_UP) {
        return;
    }
    event.key_code = [input[@"key"] intValue];
    event.unicode_codepoint = [input[@"unicode"] unsignedIntValue];
    event.x = [input[@"x"] doubleValue];
    event.y = [input[@"y"] doubleValue];
    event.delta_y = [input[@"scroll"] doubleValue];
    event.button = [input[@"button"] intValue];
    event.pointer_id = [input[@"pointer"] intValue];
    if ([input[@"cancelled"] boolValue]) {
        event.modifiers = ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    }
    if (_movies && event.type == ENGINE_INPUT_EVENT_POINTER_DOWN && _movies->SkipOnPointerDown()) return;
    engine_send_input(_session.handle(), &event);
}

- (void)requestPlatformUI:(NSString *)method arguments:(NSDictionary *)arguments
                  respond:(void (^)(engine_handle_t, id))respond {
    const auto session = _sessionGeneration;
    NSMutableDictionary *payload = [arguments mutableCopy];
    payload[@"session"] = @(session);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_channel invokeMethod:method arguments:payload result:^(id value) {
            dispatch_async(self->_queue, ^{
                const auto engine = self->_session.handle();
                if (self->_sessionGeneration == session && engine) respond(engine, value);
            });
        }];
    });
}

- (void)requestTextInput:(const std::string &)argument {
    const auto titleEnd = argument.find('\t');
    const auto promptEnd = titleEnd == std::string::npos ? titleEnd : argument.find('\t', titleEnd + 1);
    if (promptEnd == std::string::npos) {
        engine_submit_platform_response(_session.handle(), "text_input", "result=cancel");
        return;
    }
    const auto field = [&argument](size_t start, size_t length) {
        return [[NSString alloc] initWithBytes:argument.data() + start length:length
                                      encoding:NSUTF8StringEncoding] ?: @"";
    };
    NSDictionary *prompt = @{
        @"title": field(0, titleEnd),
        @"prompt": field(titleEnd + 1, promptEnd - titleEnd - 1),
        @"initial": field(promptEnd + 1, argument.size() - promptEnd - 1),
    };
    [self requestPlatformUI:@"textInput" arguments:prompt respond:^(engine_handle_t engine, id value) {
        std::string response = "result=cancel";
        if ([value isKindOfClass:NSString.class]) {
            if (const char *text = [(NSString *)value UTF8String]) {
                response = "result=ok\t";
                response += text;
            }
        }
        engine_submit_platform_response(engine, "text_input", response.c_str());
    }];
}

- (void)requestRuntimeDialog:(const std::string &)argument {
    NSString *form = [[NSString alloc] initWithBytes:argument.data() length:argument.size()
                                           encoding:NSUTF8StringEncoding] ?: @"";
    [self requestPlatformUI:@"runtimeDialog" arguments:@{@"argument": form}
                   respond:^(engine_handle_t engine, id value) {
        const bool accepted = [value isKindOfClass:NSNumber.class] && [value boolValue];
        engine_submit_platform_response(engine, "dialog", accepted ? "result=1&text=" : "result=0&text=");
    }];
}

- (void)requestMinoriChoice:(const std::string &)argument {
    const auto choices = routing::MinoriPresentation::Choices(argument);
    if (choices.empty()) {
        engine_submit_platform_response(_session.handle(), "minori_select", "index=-1");
        return;
    }
    NSMutableArray *options = [NSMutableArray arrayWithCapacity:choices.size()];
    for (const auto &choice : choices) {
        [options addObject:[NSString stringWithUTF8String:choice.c_str()] ?: @""];
    }
    [self requestPlatformUI:@"choices" arguments:@{@"options": options} respond:^(engine_handle_t engine, id value) {
        const NSInteger index = [value isKindOfClass:NSNumber.class] ? [value integerValue] : -1;
        const auto response = "index=" + std::to_string(index);
        engine_submit_platform_response(engine, "minori_select", response.c_str());
    }];
}

- (void)publishOverlay:(const routing::RuntimeOverlay &)overlay {
    NSMutableArray *labels = [NSMutableArray arrayWithCapacity:overlay.labels.size()];
    for (const auto &label : overlay.labels) {
        [labels addObject:@{
            @"text": [NSString stringWithUTF8String:label.text.c_str()] ?: @"",
            @"x": @(label.x), @"y": @(label.y), @"width": @(label.width), @"height": @(label.height),
            @"fontSize": @(label.font_size), @"color": @(label.color), @"visible": @(label.visible_characters),
        }];
    }
    NSMutableDictionary *payload = [@{
        @"session": @(_sessionGeneration),
        @"width": @(overlay.width), @"height": @(overlay.height), @"labels": labels,
    } mutableCopy];
    if (overlay.sprite) {
        const auto &sprite = *overlay.sprite;
        payload[@"sprite"] = @{
            @"path": [NSString stringWithUTF8String:sprite.path.c_str()] ?: @"",
            @"x": @(sprite.x), @"y": @(sprite.y), @"frames": @(sprite.frames), @"frame": @(sprite.frame),
        };
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_channel invokeMethod:@"runtimeOverlay" arguments:payload];
    });
}

- (void)handleSystemNnnRequest:(const routing::PlatformRequest &)request {
    if (request.operation == "runtime_open_url") {
        NSString *value = [NSString stringWithUTF8String:request.argument.c_str()];
        NSURL *url = value ? [NSURL URLWithString:value] : nil;
        NSString *scheme = url.scheme.lowercaseString;
        if (!url.host.length || !([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])) return;
        dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:url]; });
    }
}

- (void)requestWindowMode:(const std::string &)mode {
    const BOOL fullscreen = mode == "fullscreen";
    if (!fullscreen && mode != "windowed") return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = NSApp.keyWindow;
        if (window && bool(window.styleMask & NSWindowStyleMaskFullScreen) != fullscreen) {
            [window toggleFullScreen:nil];
        }
    });
}

- (void)tick {
    if ([self needsMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self tick]; });
        return;
    }
    auto engine = _session.handle();
    if (engine == nullptr) {
        return;
    }
    if (!_started) {
        uint32_t startup;
        if (engine_get_startup_state(engine, &startup) != ENGINE_RESULT_OK ||
            startup == ENGINE_STARTUP_STATE_FAILED) {
            [self failSession:EngineError(engine)];
            return;
        }
        if (startup != ENGINE_STARTUP_STATE_SUCCEEDED) {
            if (Clock::now() > _startupDeadline) {
                [self failSession:@"Opening the game took too long."];
            }
            return;
        }
        _started = YES;
        if (_runtime == "wa2" || _runtime == "minori") {
            _audio = routing::RuntimeAudio::Create(engine, _runtime);
            _movies = routing::RuntimeMovies::Create(engine, _runtime);
        }
        if (_runtime == "minori") _presentation = std::make_unique<routing::MinoriPresentation>();
        [self updatePauseFrom:NO];
    }
    if ([self isPaused]) {
        return;
    }

    const auto now = Clock::now();
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - _lastTick).count();
    _lastTick = now;
    const auto delta = static_cast<uint32_t>(std::clamp<int64_t>(elapsed, 0, 100));
    if (engine_tick(engine, delta) != ENGINE_RESULT_OK) {
        [self failSession:EngineError(engine)];
        return;
    }
    const bool systemNnn = _runtime == "systemnnn";
    const bool entisGls = _runtime == "entisgls";
    if (_audio || _movies || _presentation || systemNnn || entisGls || _runtime == "xsystem4") {
        routing::PlatformRequest request;
        for (size_t count = 0; count < 256 && routing::PollPlatformRequest(engine, request); ++count) {
            if (_audio && _audio->Handle(request)) continue;
            if (_movies && _movies->Handle(request)) continue;
            if (_presentation && _presentation->Handle(request)) continue;
            if (request.operation == "dialog") [self requestRuntimeDialog:request.argument];
            if (request.operation == "text_input") [self requestTextInput:request.argument];
            if (_presentation && request.operation == "minori_select") [self requestMinoriChoice:request.argument];
            if (systemNnn) [self handleSystemNnnRequest:request];
            if ((systemNnn || entisGls) && request.operation == "runtime_window_mode") {
                [self requestWindowMode:request.argument];
            }
            if (entisGls && request.operation == "runtime_end") {
                [self failSession:nil];
                return;
            }
            if (entisGls && request.operation == "runtime_cursor_visible") {
                [_channel invokeMethod:@"cursorVisibility" arguments:@{
                    @"session": @(_sessionGeneration), @"visible": @(request.argument != "visible=0"),
                }];
            }
        }
    }
    if (_audio) _audio->Tick(delta);
    if (_movies) _movies->Tick(delta);
    if (_presentation) {
        _presentation->Tick(delta);
        if (const auto overlay = _presentation->TakeOverlay()) [self publishOverlay:*overlay];
    }
    [self readFrame:engine];
}

- (void)readFrame:(engine_handle_t)engine {
    if ((_runtime == "xsystem4" || _runtime == "entisgls") && _rgba.empty()) {
        // These providers expose placeholders before initializing graphics.
        uint32_t rendered = 0;
        if (engine_get_frame_rendered_flag(engine, &rendered) == ENGINE_RESULT_OK && !rendered) return;
    }
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    const uint8_t *rgba = _movies ? _movies->Frame(frame) : nullptr;
    const BOOL presentingMovie = rgba != nullptr;
    if ((!presentingMovie && engine_get_frame_desc(engine, &frame) != ENGINE_RESULT_OK) ||
        frame.width == 0 || frame.height == 0 ||
        frame.pixel_format != ENGINE_PIXEL_FORMAT_RGBA8888 ||
        frame.stride_bytes < static_cast<size_t>(frame.width) * 4 ||
        (_presentingMovie == presentingMovie && _serial && _serial == frame.frame_serial)) {
        return;
    }

    const BOOL resized = frame.width != _width || frame.height != _height;
    if (resized || _pool == nullptr) {
        if (_pool) {
            CVPixelBufferPoolRelease(_pool);
            _pool = nullptr;
        }
        NSDictionary *attributes = @{
            (__bridge NSString *)kCVPixelBufferWidthKey: @(frame.width),
            (__bridge NSString *)kCVPixelBufferHeightKey: @(frame.height),
            (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        };
        if (CVPixelBufferPoolCreate(nullptr, nullptr, (__bridge CFDictionaryRef)attributes, &_pool) !=
            kCVReturnSuccess) {
            [self failSession:@"Could not create the game frame buffer pool."];
            return;
        }
    }

    CVPixelBufferRef pixels = nullptr;
    NSDictionary *limit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @3};
    if (CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            nullptr, _pool, (__bridge CFDictionaryRef)limit, &pixels) != kCVReturnSuccess) {
        return;
    }
    if (!presentingMovie) {
        _rgba.resize(static_cast<size_t>(frame.stride_bytes) * frame.height);
        if (engine_read_frame_rgba(engine, _rgba.data(), _rgba.size()) != ENGINE_RESULT_OK) {
            CVPixelBufferRelease(pixels);
            return;
        }
        rgba = _rgba.data();
    }
    if (CVPixelBufferLockBaseAddress(pixels, 0) != kCVReturnSuccess) {
        CVPixelBufferRelease(pixels);
        return;
    }
    auto *destination = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(pixels));
    const size_t destinationStride = CVPixelBufferGetBytesPerRow(pixels);
    for (uint32_t y = 0; y < frame.height; ++y) {
        const uint8_t *src = rgba + static_cast<size_t>(y) * frame.stride_bytes;
        uint8_t *dst = destination + static_cast<size_t>(y) * destinationStride;
        for (uint32_t x = 0; x < frame.width; ++x, src += 4, dst += 4) {
            dst[0] = src[2];
            dst[1] = src[1];
            dst[2] = src[0];
            dst[3] = 255;
        }
    }
    CVPixelBufferUnlockBaseAddress(pixels, 0);

    _width = frame.width;
    _height = frame.height;
    _serial = frame.frame_serial;
    _presentingMovie = presentingMovie;
    [self publishFrame:pixels];
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_textures textureFrameAvailable:self->_textureId];
        if (resized) {
            [self->_channel invokeMethod:@"frameSize" arguments:@{
                @"width": @(frame.width), @"height": @(frame.height),
            }];
        }
    });
}

@end
