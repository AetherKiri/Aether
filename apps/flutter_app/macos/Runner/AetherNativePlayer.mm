#import "AetherNativePlayer.h"
#import "AetherMajiroCursor.h"
#import "AetherWheelEvents.h"

#include "aether/native_host/yuris_flash_playback.h"

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include "aether/native_host/apple_game_cover.h"
#include "aether/native_host/apple_game_text.h"
#include "aether/native_host/frame_output_apple.h"
#include "aether/native_host/game_render_settings.h"
#include "aether/native_host/game_cards.h"
#include "aether/native_host/apple_save_transfer.h"
#include "aether/native_host/archive_import.h"
#include "aether/native_host/kirikiri_metal.h"
#include "aether/native_host/metal_provider_gpu.h"
#include "aether/native_host/launch_router.h"
#include "aether/native_host/minori_presentation.h"
#include "aether/native_host/runtime_audio.h"
#include "aether/native_host/runtime_cache.h"
#include "aether/native_host/runtime_movies.h"
#include "aether/native_host/runtime_session.h"
#include "aether/native_host/runtime_text_input.h"
#include "aether/native_host/runtime_tick_pacer.h"
#include "aether/native_host/save_exchange.h"
#include "aether/native_host/save_locations.h"
#include "aether/native_host/siglus_metal.h"
#include "aether/native_host/xsystem_modifier.h"
#include "aether/native_host/xsystem_mods.h"

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <charconv>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdlib>
#include <cstring>
#include <curl/curl.h>
#include <deque>
#include <exception>
#include <memory>
#include <mutex>
#include <optional>
#include <vector>

// The Swift generated header also declares the C save-transfer ABI.
@interface AetherHostedFlashAudio : NSObject
+ (NSString *)legacyBankForGamePath:(NSString *)game;
- (void)fill:(void *)session;
- (void)setPaused:(BOOL)paused;
- (void)stop;
@end

@interface AetherSiglusKeyState : NSObject
@property(nonatomic, readonly) NSArray<NSNumber *> *bindings;
- (instancetype)initWithEmitter:(void (^)(int32_t, BOOL, int32_t))emit;
- (void)saveBindings:(NSArray<NSNumber *> *)bindings;
- (void)keyboard:(int32_t)key down:(BOOL)down modifiers:(int32_t)modifiers;
- (void)buttonWithDevice:(NSInteger)device control:(NSInteger)control button:(NSInteger)button down:(BOOL)down;
- (void)controllerAxisWithDevice:(NSInteger)device axis:(NSInteger)axis value:(float)value
                        negative:(NSInteger)negative positive:(NSInteger)positive
                         enabled:(BOOL)enabled blocked:(BOOL)blocked;
- (void)virtualButton:(NSInteger)button down:(BOOL)down;
- (void)releaseVirtual;
- (void)releaseDevice:(NSInteger)device;
- (void)releasePhysical;
- (void)releaseAll;
@end

@interface AetherSiglusControllerMonitor : NSObject
@property(nonatomic, readonly) NSArray<NSString *> *deviceNames;
- (instancetype)initWithButton:(void (^)(NSInteger, NSInteger, BOOL))button
                          axis:(void (^)(NSInteger, NSInteger, float))axis
                    disconnect:(void (^)(NSInteger))disconnect;
- (void)stop;
@end

@interface NSView (AetherFlutterMouseCursor)
- (void)didUpdateMouseCursor:(NSCursor *)cursor;
@end

@interface AetherRuntimeMenuSelection : NSObject
@property(nonatomic, copy, nullable) NSString *command;
- (void)choose:(NSMenuItem *)sender;
@end

@implementation AetherRuntimeMenuSelection
- (void)choose:(NSMenuItem *)sender { self.command = sender.representedObject; }
@end

@interface AetherSoftPalHttpRequest : NSOperation
- (instancetype)initWithURL:(NSURL *)url completion:(void (^)(NSData *))completion;
@end

@implementation AetherSoftPalHttpRequest {
    NSURL *_url;
    void (^_completion)(NSData *);
}

static constexpr NSUInteger kSoftPalResponseLimit = 2046;

- (instancetype)initWithURL:(NSURL *)url completion:(void (^)(NSData *))completion {
    self = [super init];
    if (!self) return nil;
    _url = url;
    _completion = [completion copy];
    return self;
}

- (void)main {
    if (self.cancelled) return;
    // SoftPal games can use plain HTTP. Keep support scoped to this platform request.
    static const bool curlReady = curl_global_init(CURL_GLOBAL_DEFAULT) == CURLE_OK;
    std::unique_ptr<CURL, decltype(&curl_easy_cleanup)> curl(
        curlReady ? curl_easy_init() : nullptr, curl_easy_cleanup);
    if (!curl) {
        _completion(nil);
        return;
    }
    auto *handle = curl.get();
    NSMutableData *body = [NSMutableData data];
    curl_easy_setopt(handle, CURLOPT_URL, _url.absoluteString.UTF8String);
    // The bitmask options are available on the app's macOS 13 deployment target.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    const auto protocols = static_cast<long>(CURLPROTO_HTTP | CURLPROTO_HTTPS);
    curl_easy_setopt(handle, CURLOPT_PROTOCOLS, protocols);
    curl_easy_setopt(handle, CURLOPT_REDIR_PROTOCOLS, protocols);
#pragma clang diagnostic pop
    curl_easy_setopt(handle, CURLOPT_FOLLOWLOCATION, 1L);
    curl_easy_setopt(handle, CURLOPT_MAXREDIRS, 8L);
    curl_easy_setopt(handle, CURLOPT_TIMEOUT, 15L);
    curl_easy_setopt(handle, CURLOPT_NOSIGNAL, 1L);
    curl_easy_setopt(handle, CURLOPT_ACCEPT_ENCODING, "identity");
    curl_easy_setopt(handle, CURLOPT_MAXFILESIZE, static_cast<long>(kSoftPalResponseLimit));
    curl_easy_setopt(handle, CURLOPT_WRITEDATA, (__bridge void *)body);
    curl_easy_setopt(handle, CURLOPT_WRITEFUNCTION, +[](char *bytes, size_t size, size_t count, void *context) -> size_t {
        NSMutableData *data = (__bridge NSMutableData *)context;
        if (size && count > (kSoftPalResponseLimit - data.length) / size) return 0;
        [data appendBytes:bytes length:size * count];
        return size * count;
    });
    curl_easy_setopt(handle, CURLOPT_NOPROGRESS, 0L);
    curl_easy_setopt(handle, CURLOPT_XFERINFODATA, (__bridge void *)self);
    curl_easy_setopt(handle, CURLOPT_XFERINFOFUNCTION,
        +[](void *context, curl_off_t, curl_off_t, curl_off_t, curl_off_t) -> int {
        return ((__bridge NSOperation *)context).cancelled ? 1 : 0;
    });
    const auto result = curl_easy_perform(handle);
    long status = 0;
    curl_easy_getinfo(handle, CURLINFO_RESPONSE_CODE, &status);
    if (!self.cancelled) {
        _completion(result == CURLE_OK && status >= 200 && status < 400 ? body : nil);
    }
}

@end

namespace {

namespace routing = aether::native_host;
using Clock = std::chrono::steady_clock;

// KiriKiri and Ruffle keep thread-local state. SoftPal needs a larger stack.
class PlaybackThread {
public:
    explicit PlaybackThread(size_t stackSize) {
        const auto state = state_;
        thread_ = [[NSThread alloc] initWithBlock:^{
            for (;;) {
                @autoreleasepool {
                    dispatch_block_t work;
                    {
                        std::unique_lock lock(state->mutex);
                        state->ready.wait(lock, [&] { return state->stopping || !state->tasks.empty(); });
                        if (state->tasks.empty()) {
                            state->finished = true;
                            state->ready.notify_all();
                            return;
                        }
                        work = std::move(state->tasks.front());
                        state->tasks.pop_front();
                    }
                    work();
                }
            }
        }];
        if (stackSize) thread_.stackSize = stackSize;
        [thread_ start];
    }

    ~PlaybackThread() {
        std::unique_lock lock(state_->mutex);
        state_->stopping = true;
        state_->ready.notify_all();
        if (thread_ != NSThread.currentThread) {
            state_->ready.wait(lock, [&] { return state_->finished; });
        }
    }

    void Post(dispatch_block_t work) {
        {
            std::lock_guard lock(state_->mutex);
            state_->tasks.push_back(work);
        }
        state_->ready.notify_one();
    }

private:
    struct State {
        std::mutex mutex;
        std::condition_variable ready;
        std::deque<dispatch_block_t> tasks;
        bool stopping = false;
        bool finished = false;
    };
    std::shared_ptr<State> state_ = std::make_shared<State>();
    NSThread *thread_;
};

void PostPlaybackWork(PlaybackThread *thread, dispatch_queue_t queue, dispatch_block_t work) {
    if (thread) thread->Post(work);
    else dispatch_async(queue, work);
}

FlutterError *PlayerError(NSString *message) {
    return [FlutterError errorWithCode:@"runtime_player" message:message details:nil];
}

NSDictionary<NSString *, NSString *> *DecodeRuntimeForm(const std::string &argument) {
    NSString *form = [NSString stringWithUTF8String:argument.c_str()];
    NSMutableDictionary<NSString *, NSString *> *fields = [NSMutableDictionary dictionary];
    for (NSString *field in [form componentsSeparatedByString:@"&"]) {
        const NSRange separator = [field rangeOfString:@"="];
        if (separator.location == NSNotFound) continue;
        NSString *key = [field substringToIndex:separator.location].stringByRemovingPercentEncoding;
        NSString *value = [field substringFromIndex:NSMaxRange(separator)].stringByRemovingPercentEncoding;
        if (key && value) fields[key] = value;
    }
    return fields;
}

NSString *EncodeRuntimeField(NSString *value) {
    NSCharacterSet *literal = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:literal] ?: @"";
}

void AddRuntimeMenuItems(NSMenu *menu, NSArray *entries, AetherRuntimeMenuSelection *selection) {
    menu.autoenablesItems = NO;
    for (id value in entries) {
        if (![value isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *entry = value;
        NSString *label = [entry[@"label"] isKindOfClass:NSString.class] ? entry[@"label"] : @"";
        if (!label.length) {
            [menu addItem:NSMenuItem.separatorItem];
            continue;
        }
        // The engine appends Windows mnemonic and accelerator text to labels.
        label = [label componentsSeparatedByString:@"\t"].firstObject;
        label = [label stringByReplacingOccurrencesOfString:@"\\(&.\\)" withString:@""
                                                     options:NSRegularExpressionSearch range:NSMakeRange(0, label.length)];
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:label action:nil keyEquivalent:@""];
        NSArray *children = [entry[@"children"] isKindOfClass:NSArray.class] ? entry[@"children"] : nil;
        if (children) {
            item.submenu = [[NSMenu alloc] initWithTitle:label];
            AddRuntimeMenuItems(item.submenu, children, selection);
        } else {
            item.representedObject = [entry[@"id"] isKindOfClass:NSString.class] ? entry[@"id"] : @"";
            item.target = selection;
            item.action = @selector(choose:);
        }
        NSNumber *enabled = [entry[@"enabled"] isKindOfClass:NSNumber.class] ? entry[@"enabled"] : nil;
        NSNumber *checked = [entry[@"checked"] isKindOfClass:NSNumber.class] ? entry[@"checked"] : nil;
        item.enabled = !enabled || enabled.boolValue;
        if (checked.boolValue) item.state = NSControlStateValueOn;
        [menu addItem:item];
    }
}

NSURL *RuntimeWebURL(NSString *value) {
    NSURL *url = value ? [NSURL URLWithString:value] : nil;
    NSString *scheme = url.scheme.lowercaseString;
    return url.host.length && ([scheme isEqualToString:@"https"] || [scheme isEqualToString:@"http"])
        ? url : nil;
}

NSURL *SoftPalFileDirectory(NSInteger folder) {
    NSSearchPathDirectory directory;
    switch (folder) {
    case 0x00:
    case 0x10: directory = NSDesktopDirectory; break;
    case 0x05: directory = NSDocumentDirectory; break;
    case 0x0d: directory = NSMusicDirectory; break;
    case 0x0e: directory = NSMoviesDirectory; break;
    case 0x27: directory = NSPicturesDirectory; break;
    case 0x1a:
    case 0x1c:
    case 0x23: directory = NSApplicationSupportDirectory; break;
    default: return [NSFileManager.defaultManager homeDirectoryForCurrentUser];
    }
    return [NSFileManager.defaultManager URLsForDirectory:directory inDomains:NSUserDomainMask].firstObject;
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

id DecodeJSON(const char *json) {
    if (!json) return nil;
    auto *data = [NSData dataWithBytes:json length:std::strlen(json)];
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

NSURL *ManagedLibrary() {
    NSURL *support = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                          inDomains:NSUserDomainMask].firstObject;
    return [support URLByAppendingPathComponent:@"Games" isDirectory:YES];
}

bool IsManagedLocation(NSURL *item) {
    if (!item) return false;
    NSURL *root = ManagedLibrary();
    NSNumber *link = nil;
    [root getResourceValue:&link forKey:NSURLIsSymbolicLinkKey error:nil];
    if (link.boolValue) return false;
    auto contains = [](NSURL *parent, NSURL *child) {
        NSString *path = parent.URLByStandardizingPath.path;
        NSString *candidate = child.URLByStandardizingPath.path;
        return [candidate isEqualToString:path] || [candidate hasPrefix:[path stringByAppendingString:@"/"]];
    };
    return contains(root, item) && contains(root.URLByResolvingSymlinksInPath, item.URLByResolvingSymlinksInPath);
}

// Retain the grant separately from the selected file so engines can read sibling assets.
class GameLocation {
public:
    explicit GameLocation(NSDictionary *arguments, bool requireGrant = false) {
        NSString *path = arguments[@"path"];
        NSString *savedBookmark = arguments[@"bookmark"];
        if (![path isKindOfClass:NSString.class] || path.length == 0) return;
        if (requireGrant && (!path.isAbsolutePath || !path.UTF8String ||
                std::strlen(path.UTF8String) != [path lengthOfBytesUsingEncoding:NSUTF8StringEncoding])) return;
        NSURL *stored = [NSURL fileURLWithPath:path];
        if (id direct = arguments[@"directFile"]) {
            if (![direct isKindOfClass:NSString.class]) return;
            NSString *entry = direct;
            const char *name = entry.UTF8String;
            if (!entry.length || ![entry isEqualToString:stored.lastPathComponent] ||
                [entry containsString:@"/"] || [entry containsString:@"\\"] || !name ||
                std::strlen(name) != [entry lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) return;
            directFile_ = entry;
        }
        scopeURL_ = directFile_ ? stored.URLByDeletingLastPathComponent : stored;
        NSURL *resolved = nil;
        if ([savedBookmark isKindOfClass:NSString.class]) {
            NSData *bookmark = [[NSData alloc] initWithBase64EncodedString:savedBookmark options:0];
            if (bookmark) {
                resolved = [NSURL URLByResolvingBookmarkData:bookmark
                            options:NSURLBookmarkResolutionWithSecurityScope | NSURLBookmarkResolutionWithoutUI
                            relativeToURL:nil bookmarkDataIsStale:nullptr error:nil];
                if ([resolved startAccessingSecurityScopedResource]) {
                    scoped_ = resolved;
                    scopeURL_ = resolved;
                }
            }
        }
        // A direct-file card is bound to the directory the user authorized.
        if (directFile_ || requireGrant) {
            if (resolved) scopeURL_ = resolved;
            else if (!IsManagedLocation(scopeURL_)) scopeURL_ = nil;
        }
        location_ = item(scopeURL_);
    }

    ~GameLocation() {
        [scoped_ stopAccessingSecurityScopedResource];
    }

    GameLocation(const GameLocation &) = delete;
    GameLocation &operator=(const GameLocation &) = delete;
    NSURL *location() const { return location_; }
    NSURL *scopeLocation() const { return location_ ? scopeURL_ : nil; }
    bool isDirectFile() const { return directFile_ != nil; }

    NSURL *item(NSURL *coordinatedURL) const {
        if (!directFile_ || !coordinatedURL) return coordinatedURL;
        char *json = aether_game_cards_validate_entry_json(coordinatedURL.fileSystemRepresentation,
                                                        directFile_.UTF8String);
        NSDictionary *selection = DecodeJSON(json);
        aether_game_cards_free_json(json);
        if (![selection[@"reason"] isEqual:@""] || ![selection[@"launchFile"] isEqual:directFile_]) return nil;
        return [coordinatedURL URLByAppendingPathComponent:directFile_ isDirectory:NO];
    }

private:
    NSURL *location_ = nil;
    NSURL *scopeURL_ = nil;
    NSURL *scoped_ = nil;
    NSString *directFile_ = nil;
};

routing::LaunchCapabilities GameLaunchCapabilities() {
    const auto &sessions = routing::RegisterProviders();
    routing::LaunchCapabilities capabilities{routing::RegisteredLaunchProviders(), sessions, {"tyranoscript"}, true};
    if (aether_renpy_flutter_available()) capabilities.dedicated_players.emplace_back("renpy");
    return capabilities;
}

std::string QlieStartupScript(NSDictionary *arguments) {
    id value = arguments[@"startupScript"];
    if (![value isKindOfClass:NSString.class]) return {};
    NSString *script = value;
    const auto *utf8 = script.UTF8String;
    return utf8 ? std::string(utf8, [script lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) : std::string{};
}

routing::LaunchRoute ResolveGame(NSURL *location, NSDictionary *arguments, std::string &error) {
    routing::LaunchRequest request;
    request.path = location.fileSystemRepresentation;
    request.source = aether::game_detection::DiskFiles().FileExists(request.path)
        ? routing::LaunchSource::Direct : routing::LaunchSource::Library;
    request.host = routing::HostPreference::Native;
    NSString *launchFile = arguments[@"launchFile"];
    if (!arguments[@"directFile"] && [launchFile isKindOfClass:NSString.class]) {
        request.selected_file = launchFile.UTF8String;
    }
    if (request.source == routing::LaunchSource::Library) {
        request.qlie_startup_script = QlieStartupScript(arguments);
    }
    const auto capabilities = GameLaunchCapabilities();
    NSString *runtime = arguments[@"runtime"];
    if ([runtime isKindOfClass:NSString.class]) {
        request.previous_runtime = runtime.UTF8String ?: "";
    }
    const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
    return routing::ResolvePlaybackLaunch(environment, request, error);
}

NSDictionary *InspectGame(NSURL *location, NSString *previousRuntime, const std::string &startupScript) {
    if (!location) return nil;
    const auto capabilities = GameLaunchCapabilities();
    const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
    const auto info = routing::InspectGameImport(environment, location.fileSystemRepresentation,
                                                  previousRuntime.UTF8String ?: "", startupScript);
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
    GameLocation game(arguments);
    if (game.isDirectFile() || ![launch isKindOfClass:NSString.class]) launch = nil;
    GameLocation source(@{
        @"path": arguments[@"archivePath"] ?: @"",
        @"bookmark": arguments[@"archiveBookmark"] ?: [NSNull null],
    });
    NSURL *gameURL = game.scopeLocation();
    NSURL *sourceURL = source.location();
    if (!gameURL || (restore && !sourceURL)) {
        return [FlutterError errorWithCode:@"save_location_unavailable" message:nil details:nil];
    }

    NSString *identifier = NSUUID.UUID.UUIDString;
    NSURL *output = SaveArchiveURL(identifier, restore);
    NSError *coordinationError = nil;
    __block NSDictionary *report = nil;
    const auto *selection = &game;
    void (^exchange)(NSURL *, NSURL *) = ^(NSURL *coordinatedURL, NSURL *archive) {
        NSURL *item = selection->item(coordinatedURL);
        if (!item) return;
        auto *json = aether_save_exchange(item.fileSystemRepresentation, AppStorage().fileSystemRepresentation,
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

id RecoverMinoriSaves(NSDictionary *arguments, NSURL *source) {
    GameLocation game(arguments);
    NSURL *target = game.scopeLocation();
    if (!target) return [FlutterError errorWithCode:@"game_directory_missing" message:nil details:nil];

    const BOOL accessingSource = [source startAccessingSecurityScopedResource];
    NSError *error = nil;
    __block NSDictionary *report = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateReadingItemAtURL:source options:0 writingItemAtURL:target options:0
        error:&error byAccessor:^(NSURL *readable, NSURL *writable) {
            auto *json = aether_recover_minori_legacy_saves(writable.fileSystemRepresentation,
                                                          readable.fileSystemRepresentation);
            if (!json) return;
            report = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:nil];
            aether_save_exchange_free(json);
        }];
    if (accessingSource) [source stopAccessingSecurityScopedResource];
    if (report) return report;
    return [FlutterError errorWithCode:@"save_file_access" message:error.localizedDescription details:nil];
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

NSString *EncodeRenderPreference(id value) {
    if (![value isKindOfClass:NSDictionary.class] || ![NSJSONSerialization isValidJSONObject:value]) return nil;
    auto *data = [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

struct FrameOutputRendererDeleter {
    void operator()(aether_frame_output_apple_renderer *renderer) const {
        aether_frame_output_apple_renderer_destroy(renderer);
    }
};

NSNumber *ViewportInteger(id value) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID())
        return nil;
    const char *type = [value objCType];
    return type[0] && !type[1] && std::strchr("cCsSiIlLqQ", type[0]) ? value : nil;
}

struct YurisWindowChrome {
    NSWindowLevel level;
    bool resizable;
    bool zoomButtonEnabled;
};

struct MajiroOutput {
    NSURL *directory;
    NSURL *staged;
    NSURL *destination;
};

std::optional<int32_t> GameTextOffset(id value) {
    if (![value isKindOfClass:NSNumber.class]) return std::nullopt;
    const auto number = [value longLongValue];
    if (number < INT32_MIN || number > INT32_MAX) return std::nullopt;
    return static_cast<int32_t>(number);
}

NSError *WriteSelectedFile(NSURL *target, NSData *(^read)(NSError **)) {
    NSError *coordinationError = nil;
    __block NSError *transferError = nil;
    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
    [coordinator coordinateWritingItemAtURL:target options:NSFileCoordinatorWritingForReplacing
            error:&coordinationError byAccessor:^(NSURL *destination) {
        NSData *bytes = read(&transferError);
        if (bytes) [bytes writeToURL:destination options:NSDataWritingAtomic error:&transferError];
    }];
    return transferError ?: coordinationError;
}

NSData *RuntimeFramePNG(engine_handle_t engine) {
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    if (engine_get_frame_desc(engine, &frame) != ENGINE_RESULT_OK ||
        frame.width == 0 || frame.height == 0 || frame.pixel_format != ENGINE_PIXEL_FORMAT_RGBA8888 ||
        frame.stride_bytes < static_cast<size_t>(frame.width) * 4) return nil;

    NSMutableData *pixels = [NSMutableData dataWithLength:static_cast<size_t>(frame.stride_bytes) * frame.height];
    if (engine_read_frame_rgba(engine, pixels.mutableBytes, pixels.length) != ENGINE_RESULT_OK) return nil;
    CGDataProviderRef bytes = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    if (!bytes) return nil;
    CGColorSpaceRef colors = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(frame.width, frame.height, 8, 32, frame.stride_bytes, colors,
                                    kCGImageAlphaNoneSkipLast, bytes, nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(colors);
    CGDataProviderRelease(bytes);
    if (!image) return nil;
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithCGImage:image];
    CGImageRelease(image);
    return [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

} // namespace

@interface AetherNativePlayer () <NSSharingServicePickerDelegate>
@end

@implementation AetherNativePlayer {
    AetherWheelEvents _wheelEvents;
    uint64_t _panSession;
    uint64_t _panFocusGeneration;
    __weak NSObject<FlutterTextureRegistry> *_textures;
    __weak NSView *_flutterView;
    FlutterMethodChannel *_channel;
    int64_t _textureId;
    BOOL _terminating;

    // Serialized work owns playback state. EntisGLS still uses AppKit for SDL3.
    dispatch_queue_t _queue;
    std::unique_ptr<PlaybackThread> _ownerThread;
    std::atomic<bool> _tickPending;
    dispatch_queue_t _coverQueue;
    dispatch_queue_t _shellQueue;
    dispatch_source_t _timer;
    std::unique_ptr<GameLocation> _folder;
    NSMutableArray<NSURL *> *_runtimeFileScopes;
    std::vector<MajiroOutput> _majiroOutputs;
    dispatch_queue_t _majiroOutputQueue;
    bool _majiroOutputNeedsTick;
    bool _majiroFormOpen;
    std::optional<std::pair<NSInteger, uint64_t>> _majiroFormPreview;
    AetherSoftPalHttpRequest *_softPalHttp;
    NSString *_siglusDialogID;
    NSData *_siglusPreview;
    FlutterResult _siglusPreviewResult;
    AetherSiglusKeyState *_siglusKeys;
    BOOL _siglusWindowKey;
    BOOL _siglusControllerBlocked;
    // Accessed only from the AppKit thread.
    NSSavePanel *_runtimeFilePanel;
    NSSharingServicePicker *_siglusSharePicker;
    dispatch_block_t _siglusShareDone;
    AetherSiglusControllerMonitor *_siglusControllers;
    NSAlert *_exhibitDisplaySettings;
    NSInteger _exhibitAspect;
    __weak NSWindow *_runtimeTitleWindow;
    NSString *_previousWindowTitle;
    __weak NSWindow *_runtimeLevelWindow;
    std::optional<NSWindowLevel> _originalRuntimeWindowLevel;
    __weak NSWindow *_runtimeFullscreenWindow;
    std::optional<bool> _runtimeOriginalFullscreen;
    std::optional<bool> _runtimeDesiredFullscreen;
    std::optional<bool> _runtimeFullscreenTransition;
    bool _retryFullscreenRestore;
    uint64_t _fullscreenTransitionID;
    __weak NSWindow *_yurisChromeWindow;
    std::optional<YurisWindowChrome> _originalYurisChrome;
    // Main owns the pointer. The serial worker borrows it until completion.
    aether_archive_job *_archiveJob;
    BOOL _minoriRecoveryPending;
    // These cursor objects and their ownership belong to AppKit's thread.
    NSCursor *_majiroCursor;
    NSCursor *_displayedMajiroCursor;
    uint64_t _majiroCursorSession;
    uint64_t _majiroCursorRevision;
    uint64_t _displayedMajiroCursorRevision;
    NSInteger _displayedMajiroCursorDevice;
    // The playback owner keeps the adopted installation available for asset reads.
    std::filesystem::path _majiroCursorRoot;
    routing::RuntimeSession _session;
    std::optional<routing::ArtemisRuntimeTicks> _artemisTicks;
    routing::XSystemModifier _xsystemModifier;
    std::filesystem::path _rfvpSaveStage;
    routing::RuntimeTextInput _textInput;
    NSDictionary *_lastGameTextInput;
    std::unique_ptr<routing::RuntimeAudio> _audio;
    bool _yurisFullscreen;
    std::unique_ptr<routing::YurisFlashPlayback> _yurisFlash;
    AetherHostedFlashAudio *_yurisFlashAudio;
    uint64_t _presentedYurisFlashRevision;
    std::unique_ptr<routing::RuntimeMovies> _movies;
    std::unique_ptr<routing::MinoriPresentation> _presentation;
    std::string _runtime;
    Clock::time_point _lastTick;
    Clock::time_point _startupDeadline;
    BOOL _active;
    BOOL _pausedByUser;
    std::atomic<bool> _started;
    BOOL _waitingForPlatformReady;
    BOOL _presentingMovie;
    BOOL _kirikiriMetal;
    BOOL _presentingKirikiriTexture;
    BOOL _presentingArtemisTexture;
    BOOL _presentingSiglusTexture;
    uint64_t _serial;
    std::atomic<uint64_t> _sessionGeneration;

    uint32_t _width;
    uint32_t _height;
    aether_frame_output_size _poolSize;
    aether_frame_output_size _presentedOutputSize;
    aether_frame_output_size _outputViewport;
    bool _refreshOutputFrame;
    const char *_outputResolution;
    uint32_t _outputSampling;
    std::unique_ptr<aether_frame_output_apple_renderer, FrameOutputRendererDeleter> _outputRenderer;
    bool _frameEnhancementRequested;
    std::optional<bool> _lastFrameEnhancementActive;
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
    player->_flutterView = registrar.view;
    player->_channel = [FlutterMethodChannel methodChannelWithName:@"aether/runtime_player"
                                                   binaryMessenger:registrar.messenger];
    player->_queue = dispatch_queue_create("org.github.krkr2.runtime-player", DISPATCH_QUEUE_SERIAL);
    const bool softPal = routing::SupportsRuntime("softpal");
    if (softPal || routing::SupportsRuntime("kirikiri") || routing::SupportsRuntime("yuris")) {
        player->_ownerThread = std::make_unique<PlaybackThread>(softPal ? 8 * 1024 * 1024 : 0);
    }
    player->_tickPending.store(false);
    player->_sessionGeneration.store(0);
    player->_started.store(false);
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
    [notifications addObserver:player selector:@selector(windowFocusChanged:)
                           name:NSWindowDidBecomeKeyNotification object:nil];
    [notifications addObserver:player selector:@selector(windowFocusChanged:)
                           name:NSWindowDidResignKeyNotification object:nil];
    [notifications addObserver:player selector:@selector(majiroCursorSheetChanged:)
                           name:NSWindowWillBeginSheetNotification object:nil];
    [notifications addObserver:player selector:@selector(majiroCursorSheetChanged:)
                           name:NSWindowDidEndSheetNotification object:nil];
    for (NSNotificationName name in @[
        NSWindowWillEnterFullScreenNotification, NSWindowWillExitFullScreenNotification,
        NSWindowDidEnterFullScreenNotification, NSWindowDidExitFullScreenNotification,
    ]) {
        [notifications addObserver:player selector:@selector(fullscreenModeChanged:) name:name object:nil];
    }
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
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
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
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            NSMutableArray<NSString *> *sessions = [NSMutableArray array];
            for (const auto &id : routing::RegisterProviders()) {
                if (NSString *name = [NSString stringWithUTF8String:id.c_str()]) {
                    [sessions addObject:name];
                }
            }
            Complete(result, sessions);
        });
    } else if ([call.method isEqualToString:@"recoverLegacyMinoriSaves"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self recoverMinoriSaves:call.arguments result:result];
    } else if (([call.method isEqualToString:@"createSaveArchive"] ||
                [call.method isEqualToString:@"restoreSaveArchive"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        const BOOL restore = [call.method isEqualToString:@"restoreSaveArchive"];
        NSDictionary *arguments = call.arguments;
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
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
    } else if (([call.method isEqualToString:@"xsystemModsAvailable"] ||
                [call.method isEqualToString:@"xsystemMods"] ||
                [call.method isEqualToString:@"installXsystemMod"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self manageXSystemMods:call.arguments method:call.method result:result];
    } else if ([call.method isEqualToString:@"chooseFolder"] ||
               [call.method isEqualToString:@"chooseArchive"] ||
               [call.method isEqualToString:@"chooseLaunchFile"] ||
               [call.method isEqualToString:@"chooseCover"] ||
               [call.method isEqualToString:@"chooseGameFont"] ||
               [call.method isEqualToString:@"chooseGameTextTransfer"] ||
               [call.method isEqualToString:@"readLegacyGameCards"] ||
               [call.method isEqualToString:@"chooseSaveArchive"]) {
        const BOOL archive = [call.method isEqualToString:@"chooseArchive"];
        const BOOL launchFile = [call.method isEqualToString:@"chooseLaunchFile"];
        const BOOL cover = [call.method isEqualToString:@"chooseCover"];
        const BOOL font = [call.method isEqualToString:@"chooseGameFont"];
        const BOOL textTransfer = [call.method isEqualToString:@"chooseGameTextTransfer"];
        const BOOL legacyCards = [call.method isEqualToString:@"readLegacyGameCards"];
        const BOOL save = [call.method isEqualToString:@"chooseSaveArchive"];
        NSDictionary *arguments = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : @{};
        auto folder = std::make_shared<GameLocation>(arguments);
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.title = launchFile ? NSLocalizedString(@"Choose Launch File", nil) : NSLocalizedString(@"Import", nil);
        if (cover) panel.title = NSLocalizedString(@"Choose Cover", nil);
        if (font) panel.title = NSLocalizedString(@"Choose Game Font", nil);
        if (textTransfer) {
            panel.title = NSLocalizedString(@"Import Legacy Encoding", nil);
            panel.allowedContentTypes = @[UTTypeJSON];
        }
        if (legacyCards) {
            panel.title = NSLocalizedString(@"Import Legacy Game Cards", nil);
            panel.allowedContentTypes = @[UTTypeJSON];
        }
        if (save) {
            panel.title = NSLocalizedString(@"Choose Save Backup", nil);
            panel.allowedContentTypes = @[UTTypeZIP];
        }
        panel.canChooseDirectories = !archive && !launchFile && !cover && !font && !save && !textTransfer && !legacyCards;
        panel.canChooseFiles = !panel.canChooseDirectories;
        if (launchFile) {
            panel.directoryURL = folder->scopeLocation();
            panel.showsHiddenFiles = YES;
            NSMutableArray<UTType *> *types = [NSMutableArray array];
            for (NSString *extension in @[@"exe", @"xp3", @"hcb"]) {
                if (UTType *type = [UTType typeWithFilenameExtension:extension]) [types addObject:type];
            }
            panel.allowedContentTypes = types;
        } else if (cover) {
            panel.directoryURL = folder->scopeLocation();
            panel.allowedContentTypes = @[UTTypePNG, UTTypeJPEG, UTTypeWebP];
        } else if (font) {
            panel.directoryURL = folder->scopeLocation();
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
            if (legacyCards) {
                // AppKit starts the selected URL's scope. The reader releases it.
                dispatch_async(self->_coverQueue, ^{
                    __block id cards = nil;
                    NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
                    [coordinator coordinateReadingItemAtURL:location options:0 error:nullptr byAccessor:^(NSURL *url) {
                        char *json = aether_game_cards_read_json(url.fileSystemRepresentation);
                        cards = DecodeJSON(json);
                        aether_game_cards_free_json(json);
                    }];
                    [location stopAccessingSecurityScopedResource];
                    Complete(result, [cards isKindOfClass:NSArray.class] ? cards :
                        [FlutterError errorWithCode:@"game_cards_invalid" message:nil details:nil]);
                });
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
                [call.method isEqualToString:@"importGameTextTransfer"] ||
                [call.method isEqualToString:@"clearGameTextTransfer"] ||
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
            const BOOL usesFile = [method isEqualToString:@"importGameFont"] ||
                                  [method isEqualToString:@"importGameTextTransfer"];
            const char *value = usesFile
                ? font.location().fileSystemRepresentation
                : ([encoding isKindOfClass:NSString.class] ? encoding.UTF8String : nullptr);
            if (!root) {
                Complete(result, [FlutterError errorWithCode:@"text_file_access" message:nil details:nil]);
                return;
            }
            NSString *runtime = arguments[@"runtime"];
            const char *engine = [runtime isKindOfClass:NSString.class] ? runtime.UTF8String : "onscripter";
            const auto json = routing::AppleGameTextInLibrary(
                root.fileSystemRepresentation, engine, method.UTF8String, value ?: "",
                AppStorage().fileSystemRepresentation);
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
    } else if (([call.method isEqualToString:@"gameRenderScaling"] ||
                [call.method isEqualToString:@"gameRenderSettings"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        const BOOL scalingOnly = [call.method isEqualToString:@"gameRenderScaling"];
        dispatch_async(_coverQueue, ^{
            GameLocation selection(arguments);
            const char *path = selection.location().fileSystemRepresentation;
            if (scalingOnly) {
                const char *scaling = aether_game_render_scaling(path);
                Complete(result, scaling ? [NSString stringWithUTF8String:scaling] : nil);
                return;
            }
            char *json = aether_game_render_read_settings_json(path);
            id values = DecodeJSON(json);
            aether_game_render_free_json(json);
            Complete(result, values ?: @{});
        });
    } else if ([call.method isEqualToString:@"frameEnhancementCapabilities"]) {
        dispatch_async(_coverQueue, ^{
            Complete(result, DecodeJSON(aether_frame_output_apple_enhancement_capabilities_json()));
        });
    } else if (([call.method isEqualToString:@"launchFileOptions"] ||
                [call.method isEqualToString:@"validateLaunchFile"]) &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        const BOOL validate = [call.method isEqualToString:@"validateLaunchFile"];
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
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
                Complete(result, @{@"canSelect": @(options.can_select),
                                   @"canSetStartupScript": @(options.can_set_startup_script),
                                   @"suggestions": suggestions});
                return;
            }
            if (id portable = arguments[@"portableEntry"]) {
                if (![portable isKindOfClass:NSString.class]) {
                    Complete(result, PlayerError(@"Choose a launch file."));
                    return;
                }
                NSString *entry = portable;
                const char *relative = entry.UTF8String;
                if (!relative || std::strlen(relative) != [entry lengthOfBytesUsingEncoding:NSUTF8StringEncoding]) {
                    Complete(result, @{@"reason": @"entry_outside_game", @"launchFile": @""});
                    return;
                }
                char *json = aether_game_cards_validate_entry_json(root.fileSystemRepresentation, relative);
                id validated = DecodeJSON(json);
                aether_game_cards_free_json(json);
                Complete(result, validated ?: PlayerError(@"Choose a launch file."));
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
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            GameLocation selection(arguments);
            NSString *previousRuntime = arguments[@"previousRuntime"];
            if (![previousRuntime isKindOfClass:NSString.class]) previousRuntime = nil;
            NSDictionary *details = InspectGame(selection.location(), previousRuntime, QlieStartupScript(arguments));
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
        PostPlaybackWork(_ownerThread.get(), _queue, ^{ [self open:arguments result:result]; });
    } else if ([call.method isEqualToString:@"setOutputViewport"]) {
        NSDictionary *fields = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : nil;
        NSNumber *session = ViewportInteger(fields[@"session"]);
        NSNumber *width = ViewportInteger(fields[@"width"]);
        NSNumber *height = ViewportInteger(fields[@"height"]);
        if (!session || session.longLongValue < 0 || session.unsignedLongLongValue != _sessionGeneration ||
            width.longLongValue <= 0 || width.unsignedLongLongValue > INT32_MAX ||
            height.longLongValue <= 0 || height.unsignedLongLongValue > INT32_MAX) {
            result(@NO);
            return;
        }
        const auto generation = session.unsignedLongLongValue;
        const aether_frame_output_size viewport{width.unsignedIntValue, height.unsignedIntValue};
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            [self setOutputViewport:viewport session:generation result:result];
        });
    } else if ([call.method isEqualToString:@"runtimePlatformReady"] &&
               [call.arguments isKindOfClass:NSNumber.class]) {
        const auto generation = [call.arguments unsignedLongLongValue];
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            if (generation == self->_sessionGeneration) {
                self->_waitingForPlatformReady = NO;
            }
            Complete(result, nil);
        });
    } else if ([call.method isEqualToString:@"runtimeFormPreview"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *request = call.arguments;
        id generation = request[@"session"];
        id slot = request[@"slot"];
        id requestId = request[@"requestId"];
        if ([generation isKindOfClass:NSNumber.class] && [slot isKindOfClass:NSNumber.class] &&
            [requestId isKindOfClass:NSNumber.class] && [slot integerValue] > 0 &&
            [requestId longLongValue] > 0) {
            PostPlaybackWork(_ownerThread.get(), _queue, ^{
                const auto engine = self->_session.handle();
                if (!engine || self->_sessionGeneration != [generation unsignedLongLongValue] ||
                    !self->_majiroFormOpen) return;
                NSString *answer = [NSString stringWithFormat:@"{\"preview\":%ld}", [slot integerValue]];
                if (engine_submit_platform_response(engine, "runtime_form", answer.UTF8String) == ENGINE_RESULT_OK) {
                    self->_majiroFormPreview = {[slot integerValue], [requestId unsignedLongLongValue]};
                }
            });
        }
        result(nil);
    } else if ([call.method isEqualToString:@"majiroWindowCommand"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *request = call.arguments;
        id generation = request[@"session"];
        id command = request[@"command"];
        if (![generation isKindOfClass:NSNumber.class] || ![command isKindOfClass:NSString.class]) {
            result(PlayerError(@"Invalid game menu command."));
            return;
        }
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            const auto engine = self->_session.handle();
            if (!engine || self->_runtime != "majiro" || self->_sessionGeneration != [generation unsignedLongLongValue]) {
                Complete(result, nil);
                return;
            }
            const auto status = engine_submit_platform_response(engine, "majiro_window_menu", [command UTF8String]);
            Complete(result, status == ENGINE_RESULT_OK ? nil : PlayerError(EngineError(engine)));
        });
    } else if ([call.method isEqualToString:@"majiroCursorAppearance"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self setMajiroCursorAppearance:call.arguments];
        result(nil);
    } else if ([call.method isEqualToString:@"gameTextInputEdit"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        [self editGameText:call.arguments result:result];
    } else if ([call.method isEqualToString:@"xsystemModifier"]) {
        NSDictionary *fields = [call.arguments isKindOfClass:NSDictionary.class] ? call.arguments : nil;
        NSNumber *session = fields[@"session"];
        NSString *operation = fields[@"operation"];
        NSString *payload = fields[@"payload"] ?: @"";
        NSString *profile = fields[@"profile"] ?: @"";
        const auto validString = [](id value) {
            if (![value isKindOfClass:NSString.class]) return false;
            NSString *text = value;
            const char *bytes = text.UTF8String;
            return bytes && strlen(bytes) == [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        };
        if (![session isKindOfClass:NSNumber.class] || !validString(operation) ||
            !validString(payload) || !validString(profile)) {
            result(@{@"ok": @NO});
            return;
        }
        const uint64_t generation = session.unsignedLongLongValue;
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            if (self->_sessionGeneration != generation) {
                Complete(result, @{@"ok": @NO});
                return;
            }
            const char *snapshot = nullptr;
            const bool ok = self->_xsystemModifier.Perform(self->_session.handle(), self->_runtime, self->_started,
                operation.UTF8String, payload.UTF8String, profile.UTF8String, &snapshot);
            NSMutableDictionary *reply = [@{@"ok": @(ok)} mutableCopy];
            if (ok && snapshot) {
                NSData *data = [NSData dataWithBytes:snapshot length:strlen(snapshot)];
                NSDictionary *state = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if (state) reply[@"state"] = state;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                result(self->_sessionGeneration == generation ? reply : @{@"ok": @NO});
            });
        });
    } else if ([call.method isEqualToString:@"siglusSavePreview"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            [self saveSiglusPreview:arguments result:result];
        });
    } else if ([call.method isEqualToString:@"siglusPad"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            NSNumber *session = arguments[@"session"];
            NSNumber *button = arguments[@"button"];
            if (self->_siglusKeys && [session isKindOfClass:NSNumber.class] &&
                session.unsignedLongLongValue == self->_sessionGeneration) {
                if (!button) {
                    [self->_siglusKeys releaseVirtual];
                } else if ([button isKindOfClass:NSNumber.class] && [self acceptsSiglusInput]) {
                    [self->_siglusKeys virtualButton:button.integerValue down:[arguments[@"down"] boolValue]];
                }
            }
            Complete(result, nil);
        });
    } else if ([call.method isEqualToString:@"siglusControllerBlock"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        NSNumber *session = arguments[@"session"];
        NSNumber *blockedValue = arguments[@"blocked"];
        if ([session isKindOfClass:NSNumber.class] && [blockedValue isKindOfClass:NSNumber.class]) {
            const BOOL blocked = blockedValue.boolValue;
            [self sendSiglusControllerEvent:session.unsignedLongLongValue apply:^(AetherNativePlayer *owner) {
                if (owner->_siglusControllerBlocked == blocked) return;
                owner->_siglusControllerBlocked = blocked;
                if (blocked) [owner->_siglusKeys releasePhysical];
            }];
        }
        result(nil);
    } else if ([call.method isEqualToString:@"close"]) {
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            [self closeSession];
            Complete(result, nil);
        });
    } else if ([call.method isEqualToString:@"setPaused"] &&
               [call.arguments isKindOfClass:NSNumber.class]) {
        const BOOL paused = [call.arguments boolValue];
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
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
    } else if ([call.method isEqualToString:@"softPalNameChanged"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *reply = call.arguments;
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            NSString *argument = reply[@"argument"];
            if (self->_runtime == "softpal" && self->_session.handle() &&
                [reply[@"session"] unsignedLongLongValue] == self->_sessionGeneration &&
                [argument isKindOfClass:NSString.class]) {
                engine_submit_platform_response(self->_session.handle(), "softpal_name_editor", argument.UTF8String);
            }
            Complete(result, nil);
        });
    } else if ([call.method isEqualToString:@"input"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *input = call.arguments;
        if (NSNumber *stamp = input[@"wheelTimeMicros"]) {
            NSMutableDictionary *wheel = [input mutableCopy];
            wheel[@"scroll"] = @(_wheelEvents.consume(stamp.longLongValue, [input[@"scroll"] doubleValue]));
            input = wheel;
        }
        PostPlaybackWork(_ownerThread.get(), _queue, ^{
            [self sendInput:input];
            Complete(result, nil);
        });
    } else {
        result(FlutterMethodNotImplemented);
    }
}

- (void)recoverMinoriSaves:(NSDictionary *)arguments result:(FlutterResult)result {
    if (![arguments[@"runtime"] isEqual:@"minori"]) {
        result([FlutterError errorWithCode:@"save_location_unavailable" message:nil details:nil]);
        return;
    }
    if (_minoriRecoveryPending) {
        result([FlutterError errorWithCode:@"save_busy" message:nil details:nil]);
        return;
    }
    _minoriRecoveryPending = YES;
    FlutterResult complete = ^(id report) {
        self->_minoriRecoveryPending = NO;
        result(report);
    };
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
        if (self->_session.handle()) {
            Complete(complete, [FlutterError errorWithCode:@"save_busy" message:nil details:nil]);
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSOpenPanel *panel = [NSOpenPanel openPanel];
            panel.title = NSLocalizedString(@"Choose Legacy Save Folder", nil);
            panel.canChooseDirectories = YES;
            panel.canChooseFiles = NO;
            panel.allowsMultipleSelection = NO;
            void (^selected)(NSModalResponse) = ^(NSModalResponse response) {
                NSURL *source = response == NSModalResponseOK ? panel.URL : nil;
                if (!source) {
                    complete(nil);
                    return;
                }
                PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
                    if (self->_session.handle()) {
                        Complete(complete, [FlutterError errorWithCode:@"save_busy" message:nil details:nil]);
                        return;
                    }
                    Complete(complete, RecoverMinoriSaves(arguments, source));
                });
            };
            if (NSWindow *window = NSApp.keyWindow) {
                [panel beginSheetModalForWindow:window completionHandler:selected];
            } else {
                [panel beginWithCompletionHandler:selected];
            }
        });
    });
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
        PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
            NSError *error = WriteSelectedFile(target, read);
            [target stopAccessingSecurityScopedResource];
            Complete(result, error ? [FlutterError errorWithCode:@"write_failed"
                                                 message:error.localizedDescription details:nil] : @YES);
        });
    };
    if (NSWindow *window = NSApp.keyWindow) [panel beginSheetModalForWindow:window completionHandler:finish];
    else [panel beginWithCompletionHandler:finish];
}

- (void)manageXSystemMods:(NSDictionary *)arguments method:(NSString *)method result:(FlutterResult)result {
    const BOOL availability = [method isEqualToString:@"xsystemModsAvailable"];
    const BOOL install = [method isEqualToString:@"installXsystemMod"];
    NSString *runtime = arguments[@"runtime"];
    if (![runtime isKindOfClass:NSString.class]) {
        result(availability ? @NO : [FlutterError errorWithCode:@"invalid_game" message:nil details:nil]);
        return;
    }
    NSString *operation = install ? @"install" : arguments[@"operation"];
    if (!availability && !install && ![operation isEqual:@"list"] && ![operation isEqual:@"uninstall"]) {
        result([FlutterError errorWithCode:@"invalid_operation" message:nil details:nil]);
        return;
    }
    void (^run)(NSURL *) = ^(NSURL *source) {
        PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
            GameLocation game(arguments);
            const char *root = game.scopeLocation().fileSystemRepresentation;
            if (availability) {
                Complete(result, @(aether_xsystem_mods_available(root, runtime.UTF8String)));
                return;
            }
            if (self->_session.handle()) {
                Complete(result, [FlutterError errorWithCode:@"mod_busy" message:nil details:nil]);
                return;
            }
            const BOOL scoped = [source startAccessingSecurityScopedResource];
            NSString *modID = arguments[@"modId"];
            const char *value = source ? source.fileSystemRepresentation
                : [modID isKindOfClass:NSString.class] ? modID.UTF8String : "";
            char *json = aether_xsystem_mods_run(root, runtime.UTF8String, operation.UTF8String, value);
            if (scoped) [source stopAccessingSecurityScopedResource];
            NSData *data = json ? [NSData dataWithBytes:json length:std::strlen(json)] : nil;
            aether_xsystem_mods_free(json);
            id reply = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            Complete(result, reply ?: [FlutterError errorWithCode:@"io_failed" message:nil details:nil]);
        });
    };
    if (!install) {
        run(nil);
        return;
    }
    NSNumber *folder = arguments[@"folder"];
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = [folder isKindOfClass:NSNumber.class] && folder.boolValue;
    panel.canChooseFiles = !panel.canChooseDirectories;
    panel.allowsMultipleSelection = NO;
    void (^complete)(NSModalResponse) = ^(NSModalResponse response) {
        NSURL *source = response == NSModalResponseOK ? panel.URL : nil;
        if (source) run(source);
        else result(nil);
    };
    if (NSWindow *window = NSApp.keyWindow) [panel beginSheetModalForWindow:window completionHandler:complete];
    else [panel beginWithCompletionHandler:complete];
}

- (void)processArchive:(NSDictionary *)arguments extract:(BOOL)extract result:(FlutterResult)result {
    if (_terminating || _archiveJob) {
        result(PlayerError(_terminating ? @"The app is closing." : @"An archive import is already running."));
        return;
    }
    auto *job = aether_archive_job_create();
    if (!job) {
        result(PlayerError(@"Could not start archive import."));
        return;
    }
    _archiveJob = job;
    const BOOL placement = extract && (arguments[@"destinationPath"] || arguments[@"destinationBookmark"] ||
                                       arguments[@"layout"] || arguments[@"conflict"]);
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
        GameLocation selection(arguments, placement);
        NSURL *source = selection.location();
        NSString *password = arguments[@"password"];
        const char *secret = [password isKindOfClass:NSString.class] ? password.UTF8String : nullptr;
        __block id details = nil;
        auto decode = ^(char *json, NSURL *destination) {
            NSMutableDictionary *reply = [DecodeJSON(json) mutableCopy];
            aether_archive_free_result(json);
            NSString *path = reply[@"gamePath"];
            if (path.length) {
                NSURL *folder = [NSURL fileURLWithPath:path];
                if ([reply[@"directFile"] isKindOfClass:NSString.class])
                    folder = folder.URLByDeletingLastPathComponent;
                if (placement || reply[@"directFile"]) {
                    NSString *bookmark = nil;
                    if ([folder.URLByResolvingSymlinksInPath.URLByStandardizingPath.path isEqualToString:
                            destination.URLByResolvingSymlinksInPath.URLByStandardizingPath.path] &&
                            [arguments[@"destinationBookmark"] isKindOfClass:NSString.class])
                        bookmark = arguments[@"destinationBookmark"];
                    if (!bookmark) {
                        NSData *data = [folder bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope
                            includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
                        bookmark = [data base64EncodedStringWithOptions:0];
                    }
                    if (bookmark) reply[@"bookmark"] = bookmark;
                    else if (!IsManagedLocation(folder)) return;
                }
            }
            details = reply;
        };
        NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
        NSError *error = nil;
        if (placement && self->_session.handle()) {
            details = [FlutterError errorWithCode:@"archive_busy" message:nil details:nil];
        } else if (source && placement) {
            GameLocation grant(@{@"path": arguments[@"destinationPath"] ?: NSNull.null,
                                 @"bookmark": arguments[@"destinationBookmark"] ?: NSNull.null}, true);
            NSURL *folder = grant.location();
            NSNumber *directory = nil;
            [folder getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
            NSString *layout = arguments[@"layout"] ?: @"direct";
            NSString *conflict = arguments[@"conflict"] ?: @"keep";
            if (directory.boolValue && [(@[@"direct", @"strip"]) containsObject:layout] &&
                [(@[@"keep", @"skip", @"stop", @"replace"]) containsObject:conflict]) {
                const bool managedDestination = IsManagedLocation(folder);
                [coordinator coordinateReadingItemAtURL:source options:0 writingItemAtURL:folder options:0
                    error:&error byAccessor:^(NSURL *readable, NSURL *writable) {
                        if (managedDestination && !IsManagedLocation(writable)) return;
                        decode(aether_archive_job_extract_to(job, readable.fileSystemRepresentation,
                            writable.fileSystemRepresentation, secret, layout.UTF8String, conflict.UTF8String), writable);
                    }];
            } else {
                details = PlayerError(@"Choose a writable destination folder and a valid archive placement.");
            }
        } else if (source) {
            [coordinator coordinateReadingItemAtURL:source options:0 error:&error byAccessor:^(NSURL *readable) {
                const char *path = readable.fileSystemRepresentation;
                decode(extract ? aether_archive_job_extract(job, path, ManagedLibrary().fileSystemRepresentation, secret)
                               : aether_archive_job_inspect(job, path, secret), nil);
            }];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_archiveJob = nullptr;
            aether_archive_job_destroy(job);
            result(details ?: PlayerError(error.localizedDescription ?: @"Could not read the selected archive."));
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
    std::string recoveryError;
    const auto route = ResolveGame(location, arguments, recoveryError);
    if (!recoveryError.empty()) {
        Complete(result, PlayerError([NSString stringWithUTF8String:recoveryError.c_str()]));
        return;
    }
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
    auto writable = routing::ResolvePlaybackWritablePath(route, appStorage.fileSystemRepresentation,
        route.runtime == "qlie" ? ManagedLibrary().fileSystemRepresentation : nullptr);
    if (!writable) {
        Complete(result, PlayerError(@"The game save directory is unavailable."));
        return;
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
    NSString *font = [NSBundle.mainBundle pathForResource:@"aetherkiri-runtime-cjk" ofType:@"otf"];
    if (font.length == 0) {
        Complete(result, PlayerError(@"The bundled runtime font is missing."));
        return;
    }

    const char *configRoot = disk.DirectoryExists(location.fileSystemRepresentation)
        ? location.fileSystemRepresentation : route.root.c_str();
    if (route.runtime == "rfvp") {
        try {
            _rfvpSaveStage = routing::StageRfvpSavesForPlayback(route,
                std::filesystem::u8path(configRoot),
                std::filesystem::u8path(appStorage.fileSystemRepresentation),
                std::filesystem::u8path(cache),
                std::filesystem::u8path(ManagedLibrary().fileSystemRepresentation));
            if (!_rfvpSaveStage.empty()) writable = _rfvpSaveStage.u8string();
        } catch (const std::exception &error) {
            [self clearRfvpSaveStage];
            NSLog(@"Aether RFVP save preparation failed: %s", error.what());
            Complete(result, PlayerError(@"Could not prepare the RFVP save directory."));
            return;
        }
    }

    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = writable->c_str();
    description.cache_path_utf8 = cache.c_str();
    if (_session.Create(description, route.runtime) != ENGINE_RESULT_OK) {
        [self clearRfvpSaveStage];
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
    NSString *pluginLoadMode = arguments[@"pluginLoadMode"];
    if (![pluginLoadMode isKindOfClass:NSString.class]) pluginLoadMode = nil;
    const engine_option_t flags{"wa2.system_flags_dir", wa2Flags.c_str()};
    const engine_option_t qlieSaves{"qlie.save_directory", writable->c_str()};
    const bool configured = engine_set_option(engine, &runtime) == ENGINE_RESULT_OK &&
        engine_set_option(engine, &defaultFont) == ENGINE_RESULT_OK &&
        (wa2Flags.empty() || engine_set_option(engine, &flags) == ENGINE_RESULT_OK) &&
        (route.runtime != "qlie" || engine_set_option(engine, &qlieSaves) == ENGINE_RESULT_OK) &&
        routing::ConfigureStandaloneRuntime(engine, route, configRoot,
            appStorage.fileSystemRepresentation, pluginLoadMode.UTF8String ?: "",
            nullptr, nullptr, font.fileSystemRepresentation) == ENGINE_RESULT_OK;
    if (configured) {
        const bool artemis = _session.PrepareArtemisMetal(route.engine_option, route.entry.c_str());
        if (route.runtime == "kirikiri" && !artemis) {
            _kirikiriMetal = routing::BeginKirikiriMetalPresentation(engine);
        }
        _outputRenderer.reset(aether_frame_output_apple_renderer_create());
        NSString *frameEnhancement = EncodeRenderPreference(arguments[@"frameEnhancement"]);
        NSString *appFrameEnhancement = EncodeRenderPreference(arguments[@"appFrameEnhancement"]);
        _frameEnhancementRequested = routing::ConfigureAppleFrameEnhancement(_outputRenderer.get(), _kirikiriMetal,
            _session.ArtemisMetalEnabled(), configRoot, frameEnhancement.UTF8String, appFrameEnhancement.UTF8String);
    }
    if (!configured ||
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
    if (_runtime == "majiro") {
        _majiroCursorRoot = std::filesystem::u8path(route.root);
        const auto session = _sessionGeneration.load();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_sessionGeneration == session) self->_majiroCursorSession = session;
        });
    }
    if (_runtime == "siglus") [self startSiglusGamepad];
    if (_runtime == "yuris") {
        NSString *game = [NSString stringWithUTF8String:route.root.c_str()] ?: @"";
        NSString *legacy = [AetherHostedFlashAudio legacyBankForGamePath:game];
        _yurisFlash = std::make_unique<routing::YurisFlashPlayback>(std::filesystem::u8path(route.root),
            std::filesystem::u8path(cache) / "flash", legacy.UTF8String ?: "", font.fileSystemRepresentation);
    }
    _lastTick = Clock::now();
    _startupDeadline = _lastTick + std::chrono::seconds(30);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 60, NSEC_PER_MSEC);
    __weak AetherNativePlayer *player = self;
    const auto generation = _sessionGeneration.load();
    dispatch_source_set_event_handler(_timer, ^{
        AetherNativePlayer *owner = player;
        if (!owner) return;
        if (!owner->_ownerThread) {
            [owner tick];
            return;
        }
        if (owner->_tickPending.exchange(true)) return;
        owner->_ownerThread->Post(^{
            if (owner->_sessionGeneration == generation) [owner tick];
            owner->_tickPending.store(false);
        });
    });
    NSMutableDictionary *opened = [@{
        @"textureId": @(_textureId), @"route": LaunchDetails(route), @"session": @(_sessionGeneration.load()),
    } mutableCopy];
    const auto settings = aether_game_render_read_settings(configRoot);
    const auto preference = [&](NSString *key) -> const char * {
        NSString *value = arguments[key];
        return [value isKindOfClass:NSString.class] ? value.UTF8String : nullptr;
    };
    _outputSampling = aether_game_render_sampling_flags(
        preference(@"gameScalingOverride"), settings.scaling, preference(@"defaultGameScaling"));
    _outputResolution = aether_game_render_resolve_output_resolution(
        preference(@"gameOutputResolutionOverride"), settings.output_resolution,
        preference(@"defaultGameOutputResolution"));
    if (settings.scaling) {
        opened[@"gameFileScaling"] = [NSString stringWithUTF8String:settings.scaling];
    }
    if (_runtime == "minori") opened[@"overlayFontPath"] = font;
    // Majiro can queue the initial cursor before the first frame.
    // Artemis and QLIE boot scripts can queue a dialog before Flutter receives the session.
    // Auto selection can also open Artemis on a KiriKiri-labelled directory.
    const bool pendingArtemis = _runtime == "kirikiri" && disk.DirectoryExists(route.entry) &&
        routing::SupportsRuntime("artemis");
    _waitingForPlatformReady = pendingArtemis || _runtime == "artemis" || _runtime == "xsystem4" ||
        _runtime == "majiro" || _runtime == "qlie" || routing::IsVisualArtsLegacyRuntime(_runtime);
    if (_waitingForPlatformReady) opened[@"requiresPlatformReady"] = @YES;
    if (_siglusKeys) opened[@"siglusPad"] = @YES;
    Complete(result, opened);
    dispatch_resume(_timer);
}

- (BOOL)needsMainThread {
    return _runtime == "entisgls" && !NSThread.isMainThread;
}

- (void)setOutputViewport:(aether_frame_output_size)viewport session:(uint64_t)generation
                   result:(FlutterResult)result {
    if ([self needsMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self setOutputViewport:viewport session:generation result:result]; });
        return;
    }
    const auto engine = _session.handle();
    if (!engine || _sessionGeneration != generation) {
        Complete(result, @NO);
        return;
    }
    if (_outputViewport.width != viewport.width || _outputViewport.height != viewport.height) {
        _outputViewport = viewport;
        _refreshOutputFrame = true;
        if (_started && _width && _height) [self readFrame:engine];
    }
    Complete(result, @YES);
}

- (void)clearRfvpSaveStage {
    if (_rfvpSaveStage.empty()) return;
    std::error_code error;
    std::filesystem::remove_all(_rfvpSaveStage, error);
    _rfvpSaveStage.clear();
}

- (void)closeSession {
    if ([self needsMainThread]) {
        dispatch_sync(dispatch_get_main_queue(), ^{ [self closeSession]; });
        return;
    }
    const auto closingSession = _sessionGeneration++;
    _majiroCursorRoot.clear();
    if (_runtime == "majiro") {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_majiroCursorSession != closingSession) return;
            [self restoreMajiroCursor];
            self->_majiroCursor = nil;
            self->_majiroCursorSession = 0;
        });
    }
    [_siglusKeys releaseAll];
    _siglusKeys = nil;
    _siglusWindowKey = NO;
    _siglusControllerBlocked = NO;
    _siglusDialogID = nil;
    _siglusPreview = nil;
    if (_siglusPreviewResult) {
        Complete(_siglusPreviewResult, nil);
        _siglusPreviewResult = nil;
    }
    _majiroFormOpen = false;
    _majiroFormPreview.reset();
    [_softPalHttp cancel];
    _softPalHttp = nil;
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    _movies.reset();
    [self closeYurisFlash];
    _yurisFlash.reset();
    _presentedYurisFlashRevision = 0;
    _audio.reset();
    _presentation.reset();
    if (_started && [self isPaused]) {
        engine_resume(_session.handle());
    }
    // A save panel can complete just before the player is closed.
    if (_majiroOutputNeedsTick) {
        engine_tick(_session.handle(), 0);
        _majiroOutputNeedsTick = false;
    }
    _textInput.Reset();
    _lastGameTextInput = nil;
    _xsystemModifier.Reset(_session.handle());
    _session.Close();
    [self clearRfvpSaveStage];
    [self finishMajiroOutputs:YES];
    if (_majiroOutputQueue) {
        // The selected destinations must be updated before close completes.
        dispatch_sync(_majiroOutputQueue, ^{});
        _majiroOutputQueue = nil;
    }
    if (_kirikiriMetal) {
        routing::EndKirikiriMetalPresentation();
        _kirikiriMetal = NO;
    }
    _folder.reset();
    for (NSURL *file in _runtimeFileScopes) [file stopAccessingSecurityScopedResource];
    _runtimeFileScopes = nil;
    const bool exitYurisFullscreen = _yurisFullscreen;
    _yurisFullscreen = false;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_siglusControllers stop];
        self->_siglusControllers = nil;
        self->_siglusSharePicker.delegate = nil;
        [self->_siglusSharePicker close];
        self->_siglusSharePicker = nil;
        self->_siglusShareDone = nil;
        [self->_runtimeFilePanel cancel:nil];
        if (self->_exhibitDisplaySettings) {
            NSWindow *sheet = self->_exhibitDisplaySettings.window;
            [sheet.sheetParent endSheet:sheet returnCode:NSModalResponseCancel];
        }
        self->_exhibitAspect = 0;
        if (self->_previousWindowTitle) self->_runtimeTitleWindow.title = self->_previousWindowTitle;
        self->_previousWindowTitle = nil;
        self->_runtimeTitleWindow = nil;
        [self restoreRuntimeWindowLevel];
        [self restoreRuntimeFullscreen];
        [self restoreYurisWindowChrome];
        if (exitYurisFullscreen) {
            self->_runtimeFullscreenWindow = self->_flutterView.window;
            [self setRuntimeFullscreenTarget:false restoring:false];
        }
    });
    [self publishFrame:nullptr];
    if (_pool) {
        CVPixelBufferPoolRelease(_pool);
        _pool = nullptr;
    }
    _rgba = std::vector<uint8_t>();
    _runtime.clear();
    _artemisTicks.reset();
    _started = NO;
    _waitingForPlatformReady = NO;
    _presentingMovie = NO;
    _presentingKirikiriTexture = NO;
    _presentingArtemisTexture = NO;
    _presentingSiglusTexture = NO;
    _pausedByUser = NO;
    _serial = 0;
    _width = 0;
    _height = 0;
    _poolSize = {};
    _presentedOutputSize = {};
    _outputViewport = {};
    _refreshOutputFrame = false;
    _outputResolution = nullptr;
    _outputSampling = 0;
    _outputRenderer.reset();
    _frameEnhancementRequested = false;
    _lastFrameEnhancementActive.reset();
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
    if (_artemisTicks) _artemisTicks->Reset();
    const auto engine = _session.handle();
    const BOOL paused = [self isPaused];
    if (paused) [_siglusKeys releaseAll];
    if ((paused ? engine_pause(engine) : engine_resume(engine)) != ENGINE_RESULT_OK) return NO;
    if (paused && _runtime == "kirikiri") {
        _textInput.Reset();
        _lastGameTextInput = nil;
    }
    if (_audio) _audio->SetPaused(paused);
    if (_movies) _movies->SetPaused(paused);
    if (_yurisFlash) {
        _yurisFlash->SetGamePaused(paused);
        [_yurisFlashAudio setPaused:_yurisFlash->Paused()];
    }
    return YES;
}

- (void)applyNexasFocus:(BOOL)focused heldKeys:(int)heldKeys {
    const auto engine = _session.handle();
    if (!_started || _runtime != "nexas" || !engine) return;
    const engine_option_t focus{"nexas.window_focused", focused ? "1" : "0"};
    if (engine_set_option(engine, &focus) != ENGINE_RESULT_OK || !focused) return;
    const char mask[]{static_cast<char>('0' + heldKeys), '\0'};
    const engine_option_t keys{"nexas.focus_held_keys", mask};
    engine_set_option(engine, &keys);
}

- (int)nexasPhysicalKeys {
    const bool f2 = CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, kVK_F2);
    const bool control = (NSEvent.modifierFlags & NSEventModifierFlagControl) != 0;
    return int(f2) | (int(control) << 1);
}

- (void)activityChanged:(NSNotification *)notification {
    const BOOL active = [notification.name isEqualToString:NSApplicationDidBecomeActiveNotification];
    if (!active) [self cancelWindowPan];
    const BOOL focused = active && [self runtimeWindowReady];
    const int heldKeys = focused ? [self nexasPhysicalKeys] : 0;
    const auto session = _sessionGeneration.load();
    [self updateMajiroCursorFocus:focused];
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
        const BOOL wasPaused = [self isPaused];
        self->_active = active;
        [self updatePauseFrom:wasPaused];
        if (self->_sessionGeneration == session) [self applyNexasFocus:focused heldKeys:heldKeys];
    });
}

- (void)windowFocusChanged:(NSNotification *)notification {
    if (notification.object != _flutterView.window) return;
    const auto generation = _sessionGeneration.load();
    const BOOL key = [notification.name isEqualToString:NSWindowDidBecomeKeyNotification];
    if (!key) [self cancelWindowPan];
    const BOOL focused = key && [self runtimeWindowReady];
    const int heldKeys = focused ? [self nexasPhysicalKeys] : 0;
    [self updateMajiroCursorFocus:focused];
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
        if (self->_sessionGeneration != generation) return;
        [self applyNexasFocus:focused heldKeys:heldKeys];
        if (!self->_siglusKeys) return;
        self->_siglusWindowKey = key;
        if (!key) [self->_siglusKeys releaseAll];
    });
}

- (void)finishPlayback:(void (^)(void))completed {
    _terminating = YES;
    aether_archive_job_cancel(_archiveJob);
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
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

- (void)cancelWindowPan {
    ++_panFocusGeneration;
    _wheelEvents.cancelPan();
}

- (void)interruptScrollMomentum {
    _wheelEvents.interruptMomentum();
}

- (void)recordWheelEvent:(NSEvent *)event {
    if (event.phase == NSEventPhaseNone && event.momentumPhase == NSEventPhaseNone) {
        _wheelEvents.record(event);
        return;
    }
    if (!_started || ![self runtimeWindowReady]) return;
    const auto session = _sessionGeneration.load();
    if (_panSession != session) {
        _wheelEvents.cancelPan();
        _panSession = session;
    }
    const auto delta = _wheelEvents.pan(event);
    if (!delta) return;
    // Flutter drops AppKit momentum and merges pan, zoom and rotation. Ask its
    // current hit test about each original scroll sample, including momentum.
    NSView *view = _flutterView;
    const NSPoint point = [view convertPoint:event.locationInWindow fromView:nil];
    const auto focus = _panFocusGeneration;
    [_channel invokeMethod:@"runtimePanPosition" arguments:@{
        @"session": @(session), @"x": @(point.x), @"y": @(point.y),
    } result:^(id reply) {
        if (![reply isKindOfClass:NSDictionary.class] || ![reply[@"x"] isKindOfClass:NSNumber.class] ||
            ![reply[@"y"] isKindOfClass:NSNumber.class] || self->_panFocusGeneration != focus ||
            ![self runtimeWindowReady]) return;
        NSDictionary *input = @{@"type": @(ENGINE_INPUT_EVENT_POINTER_SCROLL),
            @"x": reply[@"x"], @"y": reply[@"y"], @"deltaX": @(delta->x), @"scroll": @(delta->y)};
        PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
            if (self->_sessionGeneration == session) [self sendInput:input];
        });
    }];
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
    event.key_code = [input[@"key"] intValue];
    event.modifiers = [input[@"modifiers"] intValue];
    if (_siglusKeys) {
        if (event.type == ENGINE_INPUT_EVENT_KEY_DOWN || event.type == ENGINE_INPUT_EVENT_KEY_UP) {
            if (event.type == ENGINE_INPUT_EVENT_KEY_UP || [self acceptsSiglusInput]) {
                [_siglusKeys keyboard:event.key_code down:event.type == ENGINE_INPUT_EVENT_KEY_DOWN
                             modifiers:event.modifiers];
            }
            return;
        }
        if (_siglusDialogID && event.type != ENGINE_INPUT_EVENT_POINTER_UP) return;
    }
    if ([self isPaused] && event.type != ENGINE_INPUT_EVENT_KEY_UP &&
        event.type != ENGINE_INPUT_EVENT_POINTER_UP) {
        return;
    }
    event.unicode_codepoint = [input[@"unicode"] unsignedIntValue];
    event.x = [input[@"x"] doubleValue];
    event.y = [input[@"y"] doubleValue];
    if (event.type == ENGINE_INPUT_EVENT_POINTER_SCROLL) event.delta_x = [input[@"deltaX"] doubleValue];
    event.delta_y = [input[@"scroll"] doubleValue];
    event.button = [input[@"button"] intValue];
    event.pointer_id = [input[@"pointer"] intValue];
    if ([input[@"cancelled"] boolValue]) {
        event.modifiers |= ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    }
    if (_movies && event.type == ENGINE_INPUT_EVENT_POINTER_DOWN && _movies->SkipOnPointerDown()) return;
    engine_send_input(_session.handle(), &event);
}

- (BOOL)acceptsSiglusInput {
    return _started && _siglusWindowKey && ![self isPaused] && !_siglusDialogID;
}

- (void)sendSiglusControllerEvent:(uint64_t)generation apply:(void (^)(AetherNativePlayer *))apply {
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
        if (self->_sessionGeneration == generation && self->_siglusKeys) apply(self);
    });
}

- (void)startSiglusGamepad {
    const auto generation = _sessionGeneration.load();
    __weak AetherNativePlayer *player = self;
    _siglusKeys = [[AetherSiglusKeyState alloc] initWithEmitter:^(int32_t key, BOOL down, int32_t modifiers) {
        AetherNativePlayer *owner = player;
        if (!owner || !owner->_session.handle()) return;
        engine_input_event_t event{};
        event.struct_size = sizeof(event);
        event.type = down ? ENGINE_INPUT_EVENT_KEY_DOWN : ENGINE_INPUT_EVENT_KEY_UP;
        event.key_code = key;
        event.modifiers = modifiers;
        engine_send_input(owner->_session.handle(), &event);
    }];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration != generation) return;
        NSWindow *window = self->_flutterView.window ?: NSApp.keyWindow;
        const BOOL key = window.isKeyWindow;
        [self sendSiglusControllerEvent:generation apply:^(AetherNativePlayer *owner) {
            owner->_siglusWindowKey = key;
        }];
        self->_siglusControllers = [[AetherSiglusControllerMonitor alloc]
            initWithButton:^(NSInteger device, NSInteger button, BOOL down) {
                [player sendSiglusControllerEvent:generation apply:^(AetherNativePlayer *owner) {
                    if ([owner acceptsSiglusInput] && !owner->_siglusControllerBlocked) {
                        [owner->_siglusKeys buttonWithDevice:device control:button button:button down:down];
                    }
                }];
            } axis:^(NSInteger device, NSInteger axis, float value) {
                [player sendSiglusControllerEvent:generation apply:^(AetherNativePlayer *owner) {
                    const bool horizontal = axis == 0;
                    [owner->_siglusKeys controllerAxisWithDevice:device axis:axis value:value
                        negative:horizontal ? 13 : 11 positive:horizontal ? 14 : 12
                        enabled:[owner acceptsSiglusInput] blocked:owner->_siglusControllerBlocked];
                }];
            } disconnect:^(NSInteger device) {
                [player sendSiglusControllerEvent:generation apply:^(AetherNativePlayer *owner) {
                    [owner->_siglusKeys releaseDevice:device];
                }];
            }];
    });
}

- (void)requestPlatformUI:(NSString *)method arguments:(NSDictionary *)arguments
                  respond:(void (^)(engine_handle_t, id))respond {
    const auto session = _sessionGeneration.load();
    NSMutableDictionary *payload = [arguments mutableCopy];
    payload[@"session"] = @(session);
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_channel invokeMethod:method arguments:payload result:^(id value) {
            PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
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

- (void)requestRuntimeForm:(const std::string &)argument {
    const BOOL majiro = _runtime == "majiro";
    if (majiro) _majiroFormOpen = true;
    NSString *form = [[NSString alloc] initWithBytes:argument.data() length:argument.size()
                                           encoding:NSUTF8StringEncoding] ?: @"";
    [self requestPlatformUI:@"runtimeForm" arguments:@{@"argument": form}
                   respond:^(engine_handle_t engine, id value) {
        if (majiro) {
            self->_majiroFormOpen = false;
            self->_majiroFormPreview.reset();
        }
        NSString *response = [value isKindOfClass:NSString.class] ? value : @"{\"result\":\"2\",\"values\":{}}";
        engine_submit_platform_response(engine, "runtime_form", response.UTF8String);
    }];
}

- (void)publishMajiroFormPreview:(const std::string &)argument {
    if (!_majiroFormOpen || !_majiroFormPreview) return;
    NSData *data = [NSData dataWithBytes:argument.data() length:argument.size()];
    id reply = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![reply isKindOfClass:NSDictionary.class]) return;
    id slot = reply[@"slot"];
    const auto [expectedSlot, requestId] = *_majiroFormPreview;
    if (![slot isKindOfClass:NSNumber.class] || [slot integerValue] != expectedSlot) return;
    _majiroFormPreview.reset();
    id png = reply[@"png"];
    const auto generation = _sessionGeneration.load();
    NSDictionary *event = @{
        @"session": @(generation), @"slot": slot, @"requestId": @(requestId),
        @"png": [png isKindOfClass:NSString.class] ? png : NSNull.null,
    };
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration == generation) {
            [self->_channel invokeMethod:@"runtimeFormPreview" arguments:event];
        }
    });
}

- (void)requestMajiroMessage:(const std::string &)argument {
    NSData *data = [NSData dataWithBytes:argument.data() length:argument.size()];
    id request = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![request isKindOfClass:NSDictionary.class]) {
        engine_submit_platform_response(_session.handle(), "majiro_message", "0");
        return;
    }
    id title = request[@"title"];
    id message = request[@"message"];
    id style = request[@"style"];
    [self requestPlatformUI:@"runtimeMessage" arguments:@{
        @"title": [title isKindOfClass:NSString.class] ? title : @"",
        @"message": [message isKindOfClass:NSString.class] ? message : @"",
        @"buttons": @([style isKindOfClass:NSNumber.class] ? [style integerValue] & 15 : 0),
    } respond:^(engine_handle_t engine, id value) {
        const bool accepted = [value isKindOfClass:NSNumber.class] && [value boolValue];
        engine_submit_platform_response(engine, "majiro_message", accepted ? "1" : "0");
    }];
}

- (void)requestRuntimePlatformDialog:(const std::string &)argument authoredTextButtons:(BOOL)authored {
    NSString *form = [[NSString alloc] initWithBytes:argument.data() length:argument.size()
                                           encoding:NSUTF8StringEncoding] ?: @"";
    [self requestPlatformUI:@"runtimePlatformDialog"
                   arguments:@{@"argument": form, @"authoredTextButtons": @(authored)}
                   respond:^(engine_handle_t engine, id value) {
        NSString *response = [value isKindOfClass:NSString.class] ? value : @"result=0&text=";
        engine_submit_platform_response(engine, "dialog", response.UTF8String);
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
        @"session": @(_sessionGeneration.load()),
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

- (void)openRuntimeURL:(NSURL *)url {
    if (!url) return;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration == session) [NSWorkspace.sharedWorkspace openURL:url];
    });
}

- (void)requestRuntimeUrl:(const std::string &)argument {
    [self openRuntimeURL:RuntimeWebURL([NSString stringWithUTF8String:argument.c_str()])];
}

- (void)requestMajiroManual:(const std::string &)argument {
    NSString *path = [NSString stringWithUTF8String:argument.c_str()];
    NSArray<NSString *> *extensions = @[@"txt", @"htm", @"html", @"pdf", @"rtf", @"hlp", @"chm"];
    if (![path hasPrefix:@"/"] || ![extensions containsObject:path.pathExtension.lowercaseString]) return;
    // ReMajiro supplies a canonical path inside the installed game.
    NSURL *url = [NSURL fileURLWithPath:path];
    NSNumber *regularFile = nil;
    if ([url getResourceValue:&regularFile forKey:NSURLIsRegularFileKey error:nil] && regularFile.boolValue) {
        [self openRuntimeURL:url];
    }
}

- (void)requestButtonDialog:(NSString *)title message:(NSString *)message buttons:(NSString *)buttons
                    respond:(void (^)(engine_handle_t, NSInteger))respond {
    NSString *form = [NSString stringWithFormat:@"title=%@&message=%@&buttons=%@",
        EncodeRuntimeField(title), EncodeRuntimeField(message), EncodeRuntimeField(buttons)];
    [self requestPlatformUI:@"runtimePlatformDialog" arguments:@{@"argument": form}
                   respond:^(engine_handle_t engine, id value) {
        NSString *response = [value isKindOfClass:NSString.class] ? value : @"";
        const NSInteger answer = [response hasPrefix:@"result="] ? [response substringFromIndex:7].integerValue : 0;
        respond(engine, answer);
    }];
}

- (void)requestEscudeDialog:(const std::string &)argument {
    NSString *text = [NSString stringWithUTF8String:argument.c_str()];
    NSArray<NSString *> *fields = [text componentsSeparatedByString:@"\t"];
    if (fields.count != 3) {
        engine_submit_platform_response(_session.handle(), "escude.dialog", "2");
        return;
    }
    NSString *buttons = @"1:OK|2:Cancel";
    NSInteger dismissed = 2;
    switch (fields[0].integerValue & 15) {
        case 0: buttons = @"1:OK"; dismissed = 1; break;
        case 2: buttons = @"3:Abort|4:Retry|5:Ignore"; break;
        case 3: buttons = @"6:Yes|7:No|2:Cancel"; break;
        case 4: buttons = @"6:Yes|7:No"; dismissed = 7; break;
        case 5: buttons = @"4:Retry|2:Cancel"; break;
    }
    [self requestButtonDialog:fields[1] message:fields[2] buttons:buttons
                       respond:^(engine_handle_t engine, NSInteger answer) {
        const auto id = std::to_string(answer >= 1 && answer <= 7 ? answer : dismissed);
        engine_submit_platform_response(engine, "escude.dialog", id.c_str());
    }];
}

- (void)closeYurisFlash {
    [_yurisFlashAudio stop];
    _yurisFlashAudio = nil;
    if (_yurisFlash) _yurisFlash->Close();
}

- (void)failYurisFlash:(const char *)reason {
    [self closeYurisFlash];
    engine_submit_platform_response(_session.handle(), "yuris.flash.ended", reason);
}

- (void)applyYurisWindowChrome:(YurisWindowChrome)chrome toWindow:(NSWindow *)window {
    window.level = chrome.level;
    const auto style = window.styleMask;
    const auto next = chrome.resizable ? style | NSWindowStyleMaskResizable : style & ~NSWindowStyleMaskResizable;
    if (next != style) window.styleMask = next;
    [window standardWindowButton:NSWindowZoomButton].enabled = chrome.zoomButtonEnabled;
}

- (void)restoreYurisWindowChrome {
    if (NSWindow *window = _yurisChromeWindow; window && _originalYurisChrome) {
        [self applyYurisWindowChrome:*_originalYurisChrome toWindow:window];
    }
    _yurisChromeWindow = nil;
    _originalYurisChrome.reset();
}

- (void)requestYurisWindow:(NSArray<NSString *> *)fields {
    const BOOL alwaysOnTop = fields[6].integerValue == 1;
    const BOOL zoomButtonEnabled = fields[9].integerValue != 0;
    const BOOL hasResize = fields.count >= 19;
    const BOOL resizable = hasResize && fields[18].integerValue != 0;
    NSString *title = fields[12];
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window;
        if (!window || self->_sessionGeneration != session) return;
        if (self->_yurisChromeWindow != window) {
            [self restoreYurisWindowChrome];
            self->_yurisChromeWindow = window;
            self->_originalYurisChrome = YurisWindowChrome{
                window.level, bool(window.styleMask & NSWindowStyleMaskResizable),
                bool([window standardWindowButton:NSWindowZoomButton].enabled),
            };
        }
        const YurisWindowChrome chrome{
            alwaysOnTop ? NSFloatingWindowLevel : NSNormalWindowLevel,
            hasResize ? resizable != NO : bool(window.styleMask & NSWindowStyleMaskResizable),
            zoomButtonEnabled != NO,
        };
        [self applyYurisWindowChrome:chrome toWindow:window];
        if (title.length) {
            if (!self->_runtimeTitleWindow) {
                self->_runtimeTitleWindow = window;
                self->_previousWindowTitle = window.title;
            }
            window.title = title;
        }
    });
}

- (void)handleYurisRequest:(const routing::PlatformRequest &)request {
    auto engine = _session.handle();
    if (request.operation == "yuris.toolbar") {
        engine_submit_platform_response(engine, "yuris.toolbar", request.argument.c_str());
    } else if (request.operation == "yuris.window") {
        NSString *value = [NSString stringWithUTF8String:request.argument.c_str()];
        NSArray<NSString *> *fields = [value componentsSeparatedByString:@"\t"];
        if (fields.count < 17 || ![fields[0] isEqualToString:@"0"]) return;
        [self requestYurisWindow:fields];
        const bool fullscreen = fields[8].integerValue != 0;
        if (fullscreen != _yurisFullscreen) {
            _yurisFullscreen = fullscreen;
            [self requestWindowMode:fullscreen ? "fullscreen" : "windowed"];
        }
    } else if (request.operation == "yuris.dialog") {
        NSString *value = [NSString stringWithUTF8String:request.argument.c_str()];
        NSArray<NSString *> *fields = [value componentsSeparatedByString:@"\t"];
        if (fields.count < 4) {
            engine_submit_platform_response(engine, "yuris.dialog", "result=cancel");
            return;
        }
        NSString *mode = fields.lastObject.lowercaseString;
        const bool yesNo = [mode isEqualToString:@"yesno"] || [mode isEqualToString:@"yesnocancel"];
        const bool canCancel = [mode isEqualToString:@"okcancel"] || [mode isEqualToString:@"yesnocancel"];
        NSString *buttons = yesNo ? @"1:Yes|2:No" : @"1:OK";
        if (canCancel) buttons = [buttons stringByAppendingString:@"|3:Cancel"];
        // The final two fields are the default text and dialog mode.
        NSString *message = [[fields subarrayWithRange:NSMakeRange(1, fields.count - 3)]
            componentsJoinedByString:@"\t"];
        [self requestButtonDialog:fields[0] message:message buttons:buttons
                           respond:^(engine_handle_t runtime, NSInteger answer) {
            const char *result = "result=cancel";
            if (answer == 1) result = yesNo ? "result=ok\tYES" : "result=ok\tOK";
            if (answer == 2 && yesNo) result = "result=ok\tNO";
            engine_submit_platform_response(runtime, "yuris.dialog", result);
        }];
    } else if (request.operation == "open_browser") {
        [self requestRuntimeUrl:request.argument];
    } else if (request.operation == "clipboard.set") {
        NSString *value = [NSString stringWithUTF8String:request.argument.c_str()];
        if (!value) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:value forType:NSPasteboardTypeString];
        });
    } else if (request.operation == "yuris.flash.play") {
        [self closeYurisFlash];
        if (!_yurisFlash || !_yurisFlash->Open(request.argument)) {
            [self failYurisFlash:"result=error&message=flash_playback_unavailable"];
            return;
        }
        _yurisFlashAudio = [[AetherHostedFlashAudio alloc] init];
        [_yurisFlashAudio setPaused:_yurisFlash->Paused()];
    } else if (request.operation == "yuris.flash.pause" && _yurisFlash) {
        _yurisFlash->SetPaused(request.argument);
        [_yurisFlashAudio setPaused:_yurisFlash->Paused()];
    } else if (request.operation == "yuris.flash.stop" || request.operation == "yuris.flash.ended") {
        [self closeYurisFlash];
        if (request.operation == "yuris.flash.ended") {
            engine_submit_platform_response(engine, "yuris.flash.ended", request.argument.c_str());
        }
    }
}

- (void)requestRuntimeWindowTitle:(NSString *)title {
    if (!title) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
        if (!window) return;
        if (!self->_runtimeTitleWindow) {
            self->_runtimeTitleWindow = window;
            self->_previousWindowTitle = window.title;
        }
        window.title = title;
    });
}

- (void)requestRuntimeFileSaving:(BOOL)saving title:(NSString *)title
                       directory:(NSURL *)directory name:(NSString *)name
                            type:(UTType *)type allowOtherTypes:(BOOL)allowOtherTypes
                    retainAccess:(BOOL)retainAccess
                         respond:(void (^)(engine_handle_t, NSURL *))respond {
    const auto session = _sessionGeneration.load();
    const bool transferPanelScope = _runtime == "majiro";
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration != session) return;
        NSSavePanel *panel;
        if (saving) {
            panel = [NSSavePanel savePanel];
        } else {
            NSOpenPanel *open = [NSOpenPanel openPanel];
            open.canChooseFiles = YES;
            open.canChooseDirectories = NO;
            open.allowsMultipleSelection = NO;
            panel = open;
        }
        if (title.length) panel.title = title;
        if (directory) panel.directoryURL = directory;
        if (saving && name.length) panel.nameFieldStringValue = name;
        if (type && (saving || !allowOtherTypes)) panel.allowedContentTypes = @[type];
        panel.allowsOtherFileTypes = allowOtherTypes;
        self->_runtimeFilePanel = panel;
        void (^selected)(NSModalResponse) = ^(NSModalResponse response) {
            if (self->_runtimeFilePanel == panel) self->_runtimeFilePanel = nil;
            NSURL *file = response == NSModalResponseOK ? panel.URL : nil;
            // Majiro takes over the scope already started by AppKit.
            const BOOL started = !transferPanelScope && [file startAccessingSecurityScopedResource];
            PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
                BOOL kept = NO;
                const auto engine = self->_session.handle();
                if (self->_sessionGeneration == session && engine) {
                    if (file && retainAccess && (transferPanelScope || started)) {
                        if (!self->_runtimeFileScopes) self->_runtimeFileScopes = [NSMutableArray array];
                        [self->_runtimeFileScopes addObject:file];
                        kept = YES;
                    }
                    respond(engine, file);
                }
                if (!kept && (transferPanelScope || started)) [file stopAccessingSecurityScopedResource];
            });
        };
        if (NSWindow *window = NSApp.keyWindow) {
            [panel beginSheetModalForWindow:window completionHandler:selected];
        } else {
            [panel beginWithCompletionHandler:selected];
        }
    });
}

- (void)reportMajiroFileError:(NSString *)message destination:(NSURL *)destination error:(NSError *)error {
    NSString *details = error.localizedDescription ?: destination.lastPathComponent;
    NSLog(@"%@: %@", message, details);
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window;
        if (!window || self->_terminating) return;
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = message;
        alert.informativeText = details ?: @"";
        [alert beginSheetModalForWindow:window completionHandler:nil];
    });
}

- (void)finishMajiroOutputs:(BOOL)closing {
    NSFileManager *files = NSFileManager.defaultManager;
    for (auto it = _majiroOutputs.begin(); it != _majiroOutputs.end();) {
        NSURL *directory = it->directory;
        NSURL *staged = it->staged;
        NSURL *destination = it->destination;
        NSString *path = staged.path;
        const BOOL ready = path && [files fileExistsAtPath:path];
        if (!ready && !closing) {
            ++it;
            continue;
        }
        [_runtimeFileScopes removeObjectIdenticalTo:destination];
        it = _majiroOutputs.erase(it);
        if (!_majiroOutputQueue) {
            _majiroOutputQueue = dispatch_queue_create("org.github.krkr2.majiro-output", DISPATCH_QUEUE_SERIAL);
        }
        dispatch_async(_majiroOutputQueue, ^{
            if (ready) {
                NSError *error = WriteSelectedFile(destination, ^NSData *(NSError **readError) {
                    return [NSData dataWithContentsOfURL:staged options:NSDataReadingMappedIfSafe error:readError];
                });
                if (error) [self reportMajiroFileError:NSLocalizedString(@"Could not write the Majiro file.", nil)
                                           destination:destination error:error];
            } else {
                [self reportMajiroFileError:NSLocalizedString(@"Majiro did not finish writing the file.", nil)
                                destination:destination error:nil];
            }
            [files removeItemAtURL:directory error:nil];
            [destination stopAccessingSecurityScopedResource];
        });
    }
}

- (void)requestMajiroFile:(const routing::PlatformRequest &)request {
    const auto operation = request.operation;
    const BOOL saving = operation != "majiro_external_load";
    const BOOL text = operation == "majiro_export_text";
    NSString *extension = text ? @"txt" : @"sav";
    NSString *suggestion = [[NSString stringWithUTF8String:request.argument.c_str()]
        stringByReplacingOccurrencesOfString:@"\\" withString:@"/"].lastPathComponent;
    NSString *name = suggestion.length && ![suggestion isEqualToString:@"."] && ![suggestion isEqualToString:@".."]
        ? suggestion : (text ? @"Transcript.txt" : @"Save.sav");
    [self requestRuntimeFileSaving:saving
                             title:saving ? NSLocalizedString(@"Save", nil) : NSLocalizedString(@"Load", nil)
                         directory:nil name:name type:[UTType typeWithFilenameExtension:extension]
                   allowOtherTypes:NO retainAccess:YES
                            respond:^(engine_handle_t engine, NSURL *file) {
        if (!saving || !file) {
            if (file && self->_majiroOutputQueue) {
                // The selected save can be the destination of a pending replacement.
                dispatch_sync(self->_majiroOutputQueue, ^{});
            }
            engine_submit_platform_response(engine, operation.c_str(), file.fileSystemRepresentation ?: "");
            return;
        }
        // Majiro commits via a sibling temporary file. Only the selected URL
        // is authorized by the save panel, so give the provider a private path.
        NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"aether-majiro.XXXXXX"];
        std::string path(pattern.fileSystemRepresentation);
        if (!mkdtemp(path.data())) {
            NSError *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            [self reportMajiroFileError:NSLocalizedString(@"Could not prepare the Majiro file.", nil)
                            destination:file error:error];
            [file stopAccessingSecurityScopedResource];
            [self->_runtimeFileScopes removeObjectIdenticalTo:file];
            engine_submit_platform_response(engine, operation.c_str(), "");
            return;
        }
        NSURL *directory = [NSURL fileURLWithFileSystemRepresentation:path.c_str()
                                                        isDirectory:YES relativeToURL:nil];
        NSURL *staged = [directory URLByAppendingPathComponent:text ? @"export.txt" : @"save.sav"];
        if (engine_submit_platform_response(engine, operation.c_str(), staged.fileSystemRepresentation) ==
            ENGINE_RESULT_OK) {
            self->_majiroOutputs.push_back({directory, staged, file});
            self->_majiroOutputNeedsTick = true;
        } else {
            [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
            [file stopAccessingSecurityScopedResource];
            [self->_runtimeFileScopes removeObjectIdenticalTo:file];
            [self reportMajiroFileError:NSLocalizedString(@"Majiro could not accept the selected file.", nil)
                            destination:file error:nil];
        }
    }];
}

- (void)requestExhibitShortcutFile:(const std::string &)operation {
    const BOOL saving = operation == "export";
    if (!saving && operation != "import") return;
    [self requestRuntimeFileSaving:saving
                            title:saving ? @"Export shortcut profile" : @"Import shortcut profile"
                        directory:nil name:@"Shortcuts.rnf" type:[UTType typeWithFilenameExtension:@"rnf"]
                  allowOtherTypes:NO retainAccess:NO respond:^(engine_handle_t engine, NSURL *file) {
        engine_submit_platform_response(engine, "exhibit_shortcut_file", file.fileSystemRepresentation ?: "");
    }];
}

- (void)requestExhibitDisplaySettings {
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window ?: NSApp.keyWindow;
        if (!window || self->_sessionGeneration != session || self->_exhibitDisplaySettings) return;

        NSAlert *settings = [[NSAlert alloc] init];
        settings.messageText = @"Display settings";
        NSPopUpButton *aspect = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 220, 26) pullsDown:NO];
        [aspect addItemsWithTitles:@[@"Fit", @"Original size", @"Fill and crop", @"Stretch"]];
        [aspect selectItemAtIndex:self->_exhibitAspect];
        settings.accessoryView = aspect;
        [settings addButtonWithTitle:@"Apply"];
        [settings addButtonWithTitle:@"Cancel"];
        [settings addButtonWithTitle:@"Keyboard shortcuts"];
        self->_exhibitDisplaySettings = settings;
        [settings beginSheetModalForWindow:window completionHandler:^(NSModalResponse response) {
            self->_exhibitDisplaySettings = nil;
            if (self->_sessionGeneration != session) return;
            if (response == NSAlertFirstButtonReturn) {
                const char *const modes[] = {"contain", "native", "cover", "stretch"};
                self->_exhibitAspect = aspect.indexOfSelectedItem;
                [self requestRuntimeAspect:modes[self->_exhibitAspect] softPal:NO];
            } else if (response == NSAlertThirdButtonReturn) {
                PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
                    const auto engine = self->_session.handle();
                    if (engine && self->_sessionGeneration == session) {
                        engine_submit_platform_response(engine, "exhibit_shortcut_editor", "");
                    }
                });
            }
        }];
    });
}

- (void)requestGameScreenshot:(BOOL)majiro {
    NSData *png = RuntimeFramePNG(_session.handle());
    if (!png) return;
    [self requestRuntimeFileSaving:YES title:@"Save game screenshot" directory:nil
                             name:majiro ? @"capture.png" : @"Screenshot.png"
                             type:UTTypePNG allowOtherTypes:NO retainAccess:majiro
                          respond:^(engine_handle_t, NSURL *file) {
        if (!file) return;
        if (!majiro) {
            if (![png writeToURL:file atomically:YES]) NSLog(@"Could not save the ExHIBIT screenshot");
            return;
        }
        // The selected destination belongs to this export even after the game closes.
        [self->_runtimeFileScopes removeObjectIdenticalTo:file];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = WriteSelectedFile(file, ^NSData *(NSError **) { return png; });
            [file stopAccessingSecurityScopedResource];
            if (error) [self reportMajiroFileError:NSLocalizedString(@"Could not save the game screenshot.", nil)
                                     destination:file error:error];
        });
    }];
}

- (void)requestSoftPalWindowGeometry {
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
        NSScreen *primary = NSScreen.screens.firstObject;
        NSScreen *screen = window.screen ?: primary;
        const NSRect screenFrame = screen ? screen.frame : NSZeroRect;
        const NSRect windowFrame = window ? window.frame : NSZeroRect;
        const CGFloat originY = primary ? NSMaxY(primary.frame) : 0;
        NSString *answer = [NSString stringWithFormat:
            @"monitor_width=%lld&monitor_height=%lld&window_x=%lld&window_y=%lld&monitor_x=%lld&monitor_y=%lld",
            static_cast<long long>(NSWidth(screenFrame)),
            static_cast<long long>(NSHeight(screenFrame)),
            static_cast<long long>(NSMinX(windowFrame)),
            static_cast<long long>(originY - NSMaxY(windowFrame)),
            static_cast<long long>(NSMinX(screenFrame)),
            static_cast<long long>(originY - NSMaxY(screenFrame))];
        PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
            if (self->_sessionGeneration == session && self->_session.handle()) {
                engine_submit_platform_response(self->_session.handle(), "softpal_window_geometry", answer.UTF8String);
            }
        });
    });
}

- (void)handleSoftPalWindowOperation:(const std::string &)operation argument:(const std::string &)argument {
    if (operation == "softpal_window_geometry") {
        [self requestSoftPalWindowGeometry];
    } else if (operation == "softpal_window_title") {
        [self requestRuntimeWindowTitle:DecodeRuntimeForm(argument)[@"title"] ?: @""];
    } else if (operation == "softpal_window_size") {
        auto fields = DecodeRuntimeForm(argument);
        const CGFloat width = std::clamp<NSInteger>([fields[@"width"] integerValue], 1, 16384);
        const CGFloat height = std::clamp<NSInteger>([fields[@"height"] integerValue], 1, 16384);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSWindow *window = NSApp.keyWindow ?: NSApp.mainWindow;
            if (window && !(window.styleMask & NSWindowStyleMaskFullScreen)) {
                [window setContentSize:NSMakeSize(width, height)];
            }
        });
    }
}

- (void)requestSoftPalHttp:(const std::string &)argument {
    NSURL *url = RuntimeWebURL(DecodeRuntimeForm(argument)[@"url"]);
    if (!url) {
        engine_submit_platform_response(_session.handle(), "softpal_http_get", "ok=0");
        return;
    }
    const auto session = _sessionGeneration.load();
    __weak AetherNativePlayer *player = self;
    _softPalHttp = [[AetherSoftPalHttpRequest alloc] initWithURL:url completion:^(NSData *data) {
        AetherNativePlayer *owner = player;
        if (!owner) return;
        NSString *reply = data
            ? [@"ok=1&body=" stringByAppendingString:EncodeRuntimeField([data base64EncodedStringWithOptions:0])]
            : @"ok=0";
        PostPlaybackWork(owner->_ownerThread.get(), owner->_queue, ^{
            if (owner->_sessionGeneration == session && owner->_session.handle()) {
                owner->_softPalHttp = nil;
                engine_submit_platform_response(owner->_session.handle(), "softpal_http_get", reply.UTF8String);
            }
        });
    }];
    AetherSoftPalHttpRequest *request = _softPalHttp;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [request start]; });
}

- (void)requestSoftPalTarget:(const std::string &)argument {
    NSString *target = DecodeRuntimeForm(argument)[@"target"];
    if (!target.length) return;
    // The provider already resolves relative files and restricts their types.
    NSURL *url = target.isAbsolutePath ? [NSURL fileURLWithPath:target] : [NSURL URLWithString:target];
    if (url) {
        dispatch_async(dispatch_get_main_queue(), ^{ [NSWorkspace.sharedWorkspace openURL:url]; });
    }
}

- (void)requestSoftPalNameEditor:(const std::string &)argument {
    NSDictionary *payload = @{
        @"session": @(_sessionGeneration.load()),
        @"fields": DecodeRuntimeForm(argument),
    };
    dispatch_async(dispatch_get_main_queue(), ^{
        [self->_channel invokeMethod:@"softPalNameEditor" arguments:payload];
    });
}

- (void)requestSoftPalStandDialog:(const std::string &)argument {
    [self requestPlatformUI:@"softPalStandDialog" arguments:@{@"fields": DecodeRuntimeForm(argument)}
                   respond:^(engine_handle_t engine, id value) {
        NSString *reply = [value isKindOfClass:NSString.class] ? value : @"accepted=0";
        engine_submit_platform_response(engine, "softpal_stand_dialog", reply.UTF8String);
    }];
}

- (void)requestSoftPalFile:(const std::string &)argument {
    auto fields = DecodeRuntimeForm(argument);
    NSString *initial = [fields[@"initial"] stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    NSURL *folder = SoftPalFileDirectory([fields[@"folder"] integerValue]);
    if (initial.isAbsolutePath) {
        folder = [NSURL fileURLWithPath:initial.stringByDeletingLastPathComponent isDirectory:YES];
    }
    NSString *extension = fields[@"extension"];
    UTType *type = extension.length ? [UTType typeWithFilenameExtension:extension] : nil;
    [self requestRuntimeFileSaving:[fields[@"save"] isEqualToString:@"1"]
                              title:fields[@"title"] directory:folder name:initial.lastPathComponent
                               type:type allowOtherTypes:YES retainAccess:YES
                            respond:^(engine_handle_t engine, NSURL *file) {
        NSString *answer = file.path.length
            ? [@"accepted=1&path=" stringByAppendingString:EncodeRuntimeField(file.path)]
            : @"accepted=0&path=";
        engine_submit_platform_response(engine, "softpal_file_dialog", answer.UTF8String);
    }];
}

- (void)finishSiglusDialog:(const char *)operation path:(NSString *)path {
    NSString *answer = [@"id=" stringByAppendingString:EncodeRuntimeField(_siglusDialogID)];
    if (path) {
        answer = [answer stringByAppendingFormat:@"&path=%@", EncodeRuntimeField(path)];
    }
    _siglusDialogID = nil;
    _siglusPreview = nil;
    engine_submit_platform_response(_session.handle(), operation, answer.UTF8String);
}

- (void)requestSiglusCapture:(NSDictionary<NSString *, NSString *> *)fields {
    const BOOL saving = [fields[@"save"] isEqualToString:@"1"];
    NSString *extension = fields[@"extension"];
    const BOOL bitmap = [extension isEqualToString:@"bmp"];
    if (!bitmap && !(saving && [extension isEqualToString:@"png"])) {
        [self finishSiglusDialog:"siglus_capture_file" path:nil];
        return;
    }
    [self requestRuntimeFileSaving:saving title:fields[@"title"] directory:nil
                              name:saving ? [fields[@"path"] lastPathComponent] : nil
                              type:bitmap ? UTTypeBMP : UTTypePNG
                   allowOtherTypes:NO retainAccess:NO
                            respond:^(engine_handle_t engine, NSURL *file) {
        [self finishSiglusDialog:"siglus_capture_file" path:file.path ?: @""];
    }];
}

- (void)saveSiglusPreview:(NSDictionary *)arguments result:(FlutterResult)result {
    NSNumber *session = arguments[@"session"];
    NSString *identifier = arguments[@"previewId"];
    NSData *preview = _siglusPreview;
    if (!preview || _siglusPreviewResult || ![session isKindOfClass:NSNumber.class] ||
        session.unsignedLongLongValue != _sessionGeneration ||
        ![identifier isKindOfClass:NSString.class] || ![_siglusDialogID isEqualToString:identifier]) {
        Complete(result, @NO);
        return;
    }
    _siglusPreviewResult = [result copy];
    [self requestRuntimeFileSaving:YES title:NSLocalizedString(@"Save screenshot", nil)
                         directory:nil name:@"capture.png" type:UTTypePNG allowOtherTypes:NO
                      retainAccess:NO respond:^(engine_handle_t engine, NSURL *file) {
        if (file && self->_siglusPreview == preview) {
            NSError *error = WriteSelectedFile(file, ^NSData *(NSError **failure) { return preview; });
            Complete(self->_siglusPreviewResult, @(!error));
        } else {
            Complete(self->_siglusPreviewResult, nil);
        }
        self->_siglusPreviewResult = nil;
    }];
}

- (void)sharingServicePicker:(NSSharingServicePicker *)picker didChooseSharingService:(NSSharingService *)service {
    if (_siglusSharePicker != picker) return;
    dispatch_block_t done = _siglusShareDone;
    _siglusShareDone = nil;
    // AppKit may still be selecting a destination through the picker.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_siglusSharePicker == picker) self->_siglusSharePicker = nil;
        if (done) done();
    });
}

- (void)presentSiglusShare:(NSString *)text preview:(NSData *)preview {
    const auto generation = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration != generation) return;
        dispatch_block_t done = ^{
            PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
                if (self->_sessionGeneration == generation && self->_session.handle()) {
                    [self finishSiglusDialog:"siglus_tweet" path:nil];
                }
            });
        };
        NSView *view = self->_flutterView ?: NSApp.keyWindow.contentView;
        // The share service can consume an image directly, with no temporary file.
        NSImage *image = preview ? [[NSImage alloc] initWithData:preview] : nil;
        NSMutableArray *items = [NSMutableArray array];
        if (text.length) [items addObject:text];
        if (image) [items addObject:image];
        if (!view.window || !items.count || (preview && !image)) {
            done();
            return;
        }
        NSSharingServicePicker *picker = [[NSSharingServicePicker alloc] initWithItems:items];
        picker.delegate = self;
        self->_siglusSharePicker = picker;
        self->_siglusShareDone = done;
        NSPoint anchor = [view convertPoint:view.window.mouseLocationOutsideOfEventStream fromView:nil];
        if (!NSPointInRect(anchor, view.bounds)) {
            anchor = NSMakePoint(NSMidX(view.bounds), NSMidY(view.bounds));
        }
        [picker showRelativeToRect:NSMakeRect(anchor.x, anchor.y, 1, 1) ofView:view preferredEdge:NSRectEdgeMaxY];
    });
}

- (void)requestSiglusShare:(NSString *)text {
    _siglusPreview = RuntimeFramePNG(_session.handle());
    NSMutableDictionary *payload = [@{@"text": text ?: @""} mutableCopy];
    if (_siglusPreview) {
        payload[@"preview"] = [FlutterStandardTypedData typedDataWithBytes:_siglusPreview];
        payload[@"previewId"] = _siglusDialogID;
    }
    [self requestPlatformUI:@"siglusShare" arguments:payload respond:^(engine_handle_t engine, id value) {
        NSDictionary *reply = [value isKindOfClass:NSDictionary.class] ? value : nil;
        id replyText = reply[@"text"];
        NSString *edited = [replyText isKindOfClass:NSString.class] ? replyText : nil;
        NSData *preview = [reply[@"image"] isEqual:@YES] ? self->_siglusPreview : nil;
        self->_siglusPreview = nil;
        if (edited && (preview || [edited stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length)) {
            [self presentSiglusShare:edited preview:preview];
        } else {
            [self finishSiglusDialog:"siglus_tweet" path:nil];
        }
    }];
}

- (void)requestSiglusBindings {
    const auto generation = _sessionGeneration.load();
    NSArray<NSNumber *> *bindings = _siglusKeys.bindings;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration != generation) return;
        NSDictionary *payload = @{
            @"session": @(generation), @"bindings": bindings,
            @"devices": self->_siglusControllers.deviceNames ?: @[],
        };
        [self->_channel invokeMethod:@"siglusBindings" arguments:payload result:^(id value) {
            PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
                if (self->_sessionGeneration != generation || !self->_session.handle()) return;
                NSArray *edited = [value isKindOfClass:NSArray.class] ? value : nil;
                if (edited.count == bindings.count) {
                    const NSUInteger invalid = [edited indexOfObjectPassingTest:^BOOL(id key, NSUInteger, BOOL *) {
                        return ![key isKindOfClass:NSNumber.class] || [key doubleValue] != [key integerValue] ||
                            [key integerValue] < 0 || [key integerValue] > 255;
                    }];
                    if (invalid == NSNotFound) [self->_siglusKeys saveBindings:edited];
                }
                [self finishSiglusDialog:"siglus_joypad_config" path:nil];
            });
        }];
    });
}

- (void)handleSiglusRequest:(const routing::PlatformRequest &)request {
    const auto &operation = request.operation;
    NSDictionary<NSString *, NSString *> *fields = DecodeRuntimeForm(request.argument);
    if (operation == "siglus_window_state") {
        [self requestWindowMode:[fields[@"mode"] integerValue] == 0 ? "windowed" : "fullscreen"];
    } else if (operation == "siglus_cursor_visible") {
        NSDictionary *payload = @{
            @"session": @(_sessionGeneration.load()), @"visible": @(![fields[@"visible"] isEqualToString:@"0"]),
        };
        dispatch_async(dispatch_get_main_queue(), ^{
            [self->_channel invokeMethod:@"cursorVisibility" arguments:payload];
        });
    } else if (operation == "siglus_capture_file" || operation == "siglus_tweet" || operation == "siglus_joypad_config") {
        NSString *identifier = fields[@"id"];
        if (!identifier.length || _siglusDialogID) return;
        _siglusDialogID = identifier;
        [_siglusKeys releaseAll];
        if (operation == "siglus_capture_file") {
            [self requestSiglusCapture:fields];
        } else if (operation == "siglus_tweet") {
            [self requestSiglusShare:fields[@"text"]];
        } else {
            [self requestSiglusBindings];
        }
    }
}

- (void)requestRuntimePopupMenu:(const std::string &)argument {
    NSData *data = [NSData dataWithBytes:argument.data() length:argument.size()];
    id entries = [NSJSONSerialization JSONObjectWithData:data options:0 error:nullptr];
    if (![entries isKindOfClass:NSArray.class] || [entries count] == 0) {
        engine_submit_platform_response(_session.handle(), "runtime_popup_menu", "");
        return;
    }
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        AetherRuntimeMenuSelection *selection = [[AetherRuntimeMenuSelection alloc] init];
        NSWindow *window = NSApp.keyWindow;
        NSView *view = window.contentView;
        if (view) {
            NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
            AddRuntimeMenuItems(menu, entries, selection);
            if (menu.numberOfItems) {
                const NSPoint point = [view convertPoint:window.mouseLocationOutsideOfEventStream fromView:nil];
                [menu popUpMenuPositioningItem:nil atLocation:point inView:view];
            }
        }
        NSString *command = selection.command ?: @"";
        dispatch_async(self->_queue, ^{
            if (self->_sessionGeneration == session && self->_session.handle()) {
                engine_submit_platform_response(self->_session.handle(), "runtime_popup_menu", command.UTF8String);
            }
        });
    });
}

- (NSDictionary *)readGameTextInput {
    aether_runtime_text_input_state state{};
    const auto engine = _session.handle();
    const bool direct = routing::VisualArtsHasTextInput(_runtime) || _runtime == "nexas";
    const bool available = direct ? _textInput.ReadDirect(engine, &state) : _textInput.Read(engine, &state);
    if (!available) return nil;
    NSMutableDictionary *reply = [@{
        @"revision": @(state.revision), @"imeActive": @(state.ime_active),
        @"attention": @(state.attention_point_valid), @"x": @(state.attention_x), @"y": @(state.attention_y),
        @"canEdit": @(state.can_edit), @"selectionStart": @(state.selection_start),
        @"selectionEnd": @(state.selection_end),
    } mutableCopy];
    if (state.text_available && state.text_utf8) {
        reply[@"text"] = [[NSString alloc] initWithBytes:state.text_utf8 length:state.text_utf8_bytes
                                                encoding:NSUTF8StringEncoding];
    }
    return reply;
}

- (void)editGameText:(NSDictionary *)fields result:(FlutterResult)result {
    id session = fields[@"session"];
    id revision = fields[@"revision"];
    id replacement = fields[@"replacement"];
    const auto start = GameTextOffset(fields[@"replaceStart"]);
    const auto end = GameTextOffset(fields[@"replaceEnd"]);
    const auto base = GameTextOffset(fields[@"selectionStart"]);
    const auto extent = GameTextOffset(fields[@"selectionEnd"]);
    if (![session isKindOfClass:NSNumber.class] || ![revision isKindOfClass:NSNumber.class] ||
        ![replacement isKindOfClass:NSString.class] || !start || !end || !base || !extent) {
        result(nil);
        return;
    }
    NSData *text = [replacement dataUsingEncoding:NSUTF8StringEncoding];
    if (!text) {
        result(nil);
        return;
    }
    PostPlaybackWork(_ownerThread.get(), _queue, ^{
        NSDictionary *reply = nil;
        const bool direct = routing::VisualArtsHasTextInput(self->_runtime) || self->_runtime == "nexas";
        if ((self->_runtime == "kirikiri" || direct) && self->_sessionGeneration == [session unsignedLongLongValue] &&
            ![self isPaused]) {
            const aether_runtime_text_edit edit{
                [revision unsignedLongLongValue], *start, *end, static_cast<const char *>(text.bytes),
                text.length, *base, *extent,
            };
            const auto engine = self->_session.handle();
            const bool applied = direct ? self->_textInput.EditDirect(engine, &edit) : self->_textInput.Edit(engine, &edit);
            if (applied) reply = [self readGameTextInput];
        }
        Complete(result, reply);
    });
}

- (void)publishGameTextInput {
    NSDictionary *state = [self readGameTextInput];
    if (!state || [state isEqualToDictionary:_lastGameTextInput]) return;
    _lastGameTextInput = state;
    const auto session = _sessionGeneration.load();
    NSMutableDictionary *event = [state mutableCopy];
    event[@"session"] = @(session);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration == session) {
            [self->_channel invokeMethod:@"gameTextInputState" arguments:event];
        }
    });
}

- (void)requestWindowMode:(const std::string &)mode {
    const BOOL fullscreen = mode == "fullscreen";
    if (!fullscreen && mode != "windowed") return;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window;
        if (!window || self->_sessionGeneration != session) return;
        self->_runtimeFullscreenWindow = window;
        [self setRuntimeFullscreenTarget:fullscreen restoring:false];
    });
}

- (void)requestRuntimeAspect:(const std::string &)argument softPal:(BOOL)softPal {
    NSString *mode;
    if (softPal) {
        int value = 0;
        const auto end = argument.data() + argument.size();
        const auto parsed = std::from_chars(argument.data(), end, value);
        if (parsed.ec != std::errc{} || parsed.ptr != end) return;
        NSString *const modes[] = {@"stretch", @"contain", @"native", @"cover"};
        mode = modes[std::clamp(value, 0, 3)];
    } else {
        mode = [NSString stringWithUTF8String:argument.c_str()];
        if (!mode) return;
    }
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration.load() != session) return;
        [self->_channel invokeMethod:@"runtimeAspectMode" arguments:@{@"session": @(session), @"mode": mode}];
    });
}

- (BOOL)runtimeWindowReady {
    NSWindow *window = _flutterView.window;
    return NSApp.isActive && window.isKeyWindow && !window.attachedSheet;
}

- (void)rememberMajiroViewCursor:(NSCursor *)cursor {
    // FlutterView restores its cached cursor after an AppKit cursorUpdate.
    NSView *view = _flutterView;
    if ([view respondsToSelector:@selector(didUpdateMouseCursor:)]) {
        [view didUpdateMouseCursor:cursor];
    }
}

- (void)restoreMajiroCursor {
    if (!_displayedMajiroCursor) return;
    NSCursor *current = NSCursor.currentCursor;
    if (!current || current == _displayedMajiroCursor) {
        current = NSCursor.arrowCursor;
        [current set];
    }
    [self rememberMajiroViewCursor:current];
    _displayedMajiroCursor = nil;
}

- (void)updateMajiroCursorFocus:(BOOL)focused {
    if (!_majiroCursorSession || _majiroCursorSession != _sessionGeneration) return;
    if (!focused) [self restoreMajiroCursor];
    [_channel invokeMethod:@"majiroCursorFocus" arguments:@{
        @"session": @(_majiroCursorSession), @"focused": @(focused),
    }];
}

- (void)majiroCursorSheetChanged:(NSNotification *)notification {
    if (notification.object != _flutterView.window) return;
    const BOOL ended = [notification.name isEqualToString:NSWindowDidEndSheetNotification];
    [self updateMajiroCursorFocus:ended && [self runtimeWindowReady]];
}

- (void)setMajiroCursorAppearance:(NSDictionary *)arguments {
    NSNumber *session = arguments[@"session"], *revision = arguments[@"revision"], *device = arguments[@"device"];
    NSNumber *active = arguments[@"active"];
    if (![session isKindOfClass:NSNumber.class] || (revision && ![revision isKindOfClass:NSNumber.class]) ||
        ![device isKindOfClass:NSNumber.class] || ![active isKindOfClass:NSNumber.class] ||
        session.unsignedLongLongValue != _majiroCursorSession || _majiroCursorSession != _sessionGeneration) return;
    if (!active.boolValue) {
        if ((!revision || _displayedMajiroCursorRevision == revision.unsignedLongLongValue) &&
            _displayedMajiroCursorDevice == device.integerValue) [self restoreMajiroCursor];
        return;
    }
    if (!_majiroCursor || !revision || revision.unsignedLongLongValue != _majiroCursorRevision ||
        ![self runtimeWindowReady]) return;
    _displayedMajiroCursor = _majiroCursor;
    _displayedMajiroCursorRevision = revision.unsignedLongLongValue;
    _displayedMajiroCursorDevice = device.integerValue;
    [_displayedMajiroCursor set];
    [self rememberMajiroViewCursor:_displayedMajiroCursor];
}

- (void)requestMajiroCursorImage:(const std::string &)argument {
    NSData *bytes = aether::majiro_cursor::ReadAsset(_majiroCursorRoot, std::filesystem::u8path(argument));
    if (!bytes) return;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration != session || self->_majiroCursorSession != session) return;
        NSCursor *cursor = aether::majiro_cursor::Decode(bytes);
        if (!cursor) return;
        self->_majiroCursor = cursor;
        [self->_channel invokeMethod:@"majiroCursorImage" arguments:@{
            @"session": @(session), @"revision": @(++self->_majiroCursorRevision),
            @"focused": @([self runtimeWindowReady]),
        }];
    });
}

- (void)requestRuntimeCursorWarp:(const std::string &)argument {
    const auto fields = DecodeRuntimeForm(argument);
    const auto read = [&](NSString *key, double &value) {
        NSString *text = fields[key];
        if (!text.length) return false;
        NSScanner *scanner = [NSScanner scannerWithString:text];
        return [scanner scanDouble:&value] && [scanner isAtEnd] && std::isfinite(value);
    };
    double x, y, width, height;
    if (!read(@"x", x) || !read(@"y", y) || !read(@"width", width) || !read(@"height", height) ||
        x < 0 || y < 0 || x >= width || y >= height) return;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window;
        if (!window || window != NSApp.keyWindow || !NSApp.isActive || window.attachedSheet ||
            self->_sessionGeneration.load() != session) return;
        [self->_channel invokeMethod:@"runtimeCursorWarp"
            arguments:@{@"session": @(session), @"u": @(x / width), @"v": @(y / height)}
            result:^(id answer) {
                NSView *view = self->_flutterView;
                if (!view || view.window != window || window != NSApp.keyWindow ||
                    !NSApp.isActive || window.attachedSheet || self->_sessionGeneration.load() != session ||
                    ![answer isKindOfClass:NSDictionary.class]) return;
                const auto position = (NSDictionary *)answer;
                NSNumber *pointX = position[@"x"], *pointY = position[@"y"];
                NSNumber *viewWidth = position[@"viewWidth"], *viewHeight = position[@"viewHeight"];
                if (![pointX isKindOfClass:NSNumber.class] || ![pointY isKindOfClass:NSNumber.class] ||
                    ![viewWidth isKindOfClass:NSNumber.class] || ![viewHeight isKindOfClass:NSNumber.class]) return;
                const auto bounds = view.bounds;
                const double logicalX = pointX.doubleValue, logicalY = pointY.doubleValue;
                // Recheck the view bounds in case a resize happened after Flutter laid out the frame.
                if (!(std::abs(viewWidth.doubleValue - NSWidth(bounds)) <= 1 &&
                      std::abs(viewHeight.doubleValue - NSHeight(bounds)) <= 1 &&
                      logicalX >= 0 && logicalX < NSWidth(bounds) &&
                      logicalY >= 0 && logicalY < NSHeight(bounds))) return;
                NSPoint local = NSMakePoint(NSMinX(bounds) + logicalX,
                    view.isFlipped ? NSMinY(bounds) + logicalY : NSMaxY(bounds) - logicalY);
                const auto point = [window convertPointToScreen:[view convertPoint:local toView:nil]];
                for (NSScreen *screen in NSScreen.screens) {
                    const auto frame = screen.frame;
                    if (point.x >= NSMinX(frame) && point.x < NSMaxX(frame) &&
                        point.y > NSMinY(frame) && point.y <= NSMaxY(frame)) {
                        NSNumber *number = screen.deviceDescription[@"NSScreenNumber"];
                        if (!number || self->_sessionGeneration.load() != session) return;
                        const auto display = CGDisplayBounds(number.unsignedIntValue);
                        if (CGRectIsEmpty(display)) return;
                        const auto u = (point.x - NSMinX(frame)) / NSWidth(frame);
                        const auto v = (NSMaxY(frame) - point.y) / NSHeight(frame);
                        CGWarpMouseCursorPosition(CGPointMake(CGRectGetMinX(display) + u * CGRectGetWidth(display),
                                                               CGRectGetMinY(display) + v * CGRectGetHeight(display)));
                        return;
                    }
                }
            }];
    });
}

- (void)requestSessionWindowMode:(const std::string &)mode {
    const BOOL fullscreen = mode == "fullscreen";
    const BOOL minimize = mode == "minimized";
    if (!fullscreen && !minimize && mode != "windowed") return;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window;
        if (!window || self->_sessionGeneration != session) return;
        if (minimize) {
            [window miniaturize:nil];
            return;
        }
        self->_runtimeFullscreenWindow = window;
        if (!self->_runtimeOriginalFullscreen) {
            const bool current = bool(window.styleMask & NSWindowStyleMaskFullScreen);
            // A replacement session can arrive while restoration is in flight.
            self->_runtimeOriginalFullscreen = self->_runtimeDesiredFullscreen.value_or(
                self->_runtimeFullscreenTransition.value_or(current));
        }
        [self setRuntimeFullscreenTarget:fullscreen restoring:false];
    });
}

- (void)setRuntimeFullscreenTarget:(bool)fullscreen restoring:(bool)restoring {
    _runtimeDesiredFullscreen = fullscreen;
    _retryFullscreenRestore = restoring;
    [self applyRuntimeFullscreen];
}

- (void)trackRuntimeFullscreenTransition:(bool)fullscreen {
    if (_runtimeFullscreenTransition == fullscreen) return;
    _runtimeFullscreenTransition = fullscreen;
    const auto transition = ++_fullscreenTransitionID;
    // AppKit can reject a toggle without sending a completion notification.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self->_runtimeFullscreenTransition && self->_fullscreenTransitionID == transition) {
            [self fullscreenTransitionFailedForWindow:self->_runtimeFullscreenWindow];
        }
    });
}

- (void)applyRuntimeFullscreen {
    if (_runtimeFullscreenTransition || !_runtimeDesiredFullscreen) return;
    NSWindow *window = _runtimeFullscreenWindow;
    if (!window || _terminating ||
        bool(window.styleMask & NSWindowStyleMaskFullScreen) == *_runtimeDesiredFullscreen) {
        _runtimeDesiredFullscreen.reset();
        return;
    }
    [self trackRuntimeFullscreenTransition:*_runtimeDesiredFullscreen];
    [window toggleFullScreen:nil];
}

- (void)restoreRuntimeFullscreen {
    if (!_runtimeOriginalFullscreen) return;
    const bool original = *_runtimeOriginalFullscreen;
    _runtimeOriginalFullscreen.reset();
    [self setRuntimeFullscreenTarget:original restoring:true];
}

- (void)fullscreenModeChanged:(NSNotification *)notification {
    NSWindow *window = notification.object;
    if (window != _flutterView.window && window != _runtimeFullscreenWindow) return;
    _runtimeFullscreenWindow = window;
    if ([notification.name isEqualToString:NSWindowWillEnterFullScreenNotification]) {
        [self trackRuntimeFullscreenTransition:true];
    } else if ([notification.name isEqualToString:NSWindowWillExitFullScreenNotification]) {
        [self trackRuntimeFullscreenTransition:false];
    } else {
        _runtimeFullscreenTransition.reset();
        const bool fullscreen = [notification.name isEqualToString:NSWindowDidEnterFullScreenNotification];
        if (_runtimeDesiredFullscreen == fullscreen) {
            // AppKit is already at the requested mode. A later user toggle is a new action.
            _runtimeDesiredFullscreen.reset();
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [self applyRuntimeFullscreen]; });
    }
}

- (void)fullscreenTransitionFailedForWindow:(NSWindow *)window {
    if (window != _runtimeFullscreenWindow) return;
    const auto failed = _runtimeFullscreenTransition;
    _runtimeFullscreenTransition.reset();
    if (!_runtimeDesiredFullscreen) return;
    if (!failed || _runtimeDesiredFullscreen == failed) {
        // Retry one interrupted restoration after AppKit unwinds the failed toggle.
        if (!_retryFullscreenRestore) {
            _runtimeDesiredFullscreen.reset();
            return;
        }
        _retryFullscreenRestore = false;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self applyRuntimeFullscreen]; });
}

- (void)restoreRuntimeWindowLevel {
    if (NSWindow *window = _runtimeLevelWindow; window && _originalRuntimeWindowLevel) {
        window.level = *_originalRuntimeWindowLevel;
    }
    _runtimeLevelWindow = nil;
    _originalRuntimeWindowLevel.reset();
}

- (void)requestRuntimeWindowOnTop:(const std::string &)argument {
    if (argument != "0" && argument != "1") return;
    const NSWindowLevel level = argument == "1" ? NSFloatingWindowLevel : NSNormalWindowLevel;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *window = self->_flutterView.window;
        if (!window || self->_sessionGeneration != session) return;
        if (self->_runtimeLevelWindow != window) {
            [self restoreRuntimeWindowLevel];
            self->_runtimeLevelWindow = window;
            self->_originalRuntimeWindowLevel = window.level;
        }
        window.level = level;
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
        [self clearRfvpSaveStage];
        _started = YES;
        if (routing::RuntimeUsesArtemis(engine, _runtime)) {
            _runtime = "artemis";
            _artemisTicks.emplace();
            _lastTick = Clock::now();
        }
        if (_runtime == "wa2" || _runtime == "minori" || _runtime == "bgi" || _runtime == "kaguya" ||
            _runtime == "escude" || _runtime == "yuris" || _runtime == "systemc" || _runtime == "advhd" ||
            _runtime == "nexas") {
            _audio = routing::RuntimeAudio::Create(engine, _runtime);
            _movies = routing::RuntimeMovies::Create(engine, _runtime);
        }
        if (_runtime == "minori") _presentation = std::make_unique<routing::MinoriPresentation>();
        [self updatePauseFrom:NO];
        if (_runtime == "nexas") {
            const auto session = _sessionGeneration.load();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_sessionGeneration != session) return;
                const BOOL focused = [self runtimeWindowReady];
                const int heldKeys = focused ? [self nexasPhysicalKeys] : 0;
                PostPlaybackWork(self->_ownerThread.get(), self->_queue, ^{
                    if (self->_sessionGeneration == session) [self applyNexasFocus:focused heldKeys:heldKeys];
                });
            });
        }
    }
    if ([self isPaused]) {
        if (_refreshOutputFrame && _width && _height) [self readFrame:engine];
        return;
    }

    const auto now = Clock::now();
    const auto elapsed = now - _lastTick;
    _lastTick = now;
    auto step = std::optional<uint32_t>{static_cast<uint32_t>(std::clamp<int64_t>(
        std::chrono::duration_cast<std::chrono::milliseconds>(elapsed).count(), 0, 100))};
    if (_artemisTicks) step = _artemisTicks->Advance(std::chrono::duration<double>(elapsed).count());
    const auto delta = step.value_or(0);
    _majiroOutputNeedsTick = false;
    const bool visualArts = routing::IsVisualArtsLegacyRuntime(_runtime);
    const bool nexas = _runtime == "nexas";
    if (step && engine_tick(engine, delta) != ENGINE_RESULT_OK) {
        const char *error = engine_get_last_error(engine);
        [self failSession:((_runtime == "advhd" || visualArts || nexas) && error && routing::RuntimeRequestedExit(error))
            ? nil : EngineError(engine)];
        return;
    }
    if (_runtime == "kirikiri" ||
        ((routing::VisualArtsHasTextInput(_runtime) || nexas) && !_waitingForPlatformReady)) {
        [self publishGameTextInput];
    }
    if (!_majiroOutputs.empty()) [self finishMajiroOutputs:NO];
    const bool systemNnn = _runtime == "systemnnn";
    const bool entisGls = _runtime == "entisgls";
    const bool majiro = _runtime == "majiro";
    const bool siglus = _runtime == "siglus";
    const bool catSystem = _runtime == "catsystem2";
    const bool artemis = _runtime == "artemis";
    const bool exhibit = _runtime == "exhibit";
    const bool kaguya = _runtime == "kaguya";
    const bool softPal = _runtime == "softpal";
    const bool escude = _runtime == "escude";
    const bool yuris = _runtime == "yuris";
    const bool systemC = _runtime == "systemc";
    const bool advhd = _runtime == "advhd";
    const bool handlesRuntimeRequests = _audio || _movies || _presentation || systemNnn || entisGls ||
        majiro || siglus || catSystem || artemis || exhibit || kaguya || softPal || escude || yuris || systemC || advhd ||
        _runtime == "xsystem4" || _runtime == "qlie" || visualArts;
    routing::PlatformRequest request;
    for (size_t count = 0; !_waitingForPlatformReady && count < 256 && routing::PollPlatformRequest(engine, request); ++count) {
        if (request.operation == "runtime_aspect_mode" || (softPal && request.operation == "softpal_aspect_mode")) {
            [self requestRuntimeAspect:request.argument softPal:request.operation == "softpal_aspect_mode"];
            continue;
        }
        if (request.operation == "runtime_cursor_warp" || (softPal && request.operation == "softpal_cursor_warp")) {
            [self requestRuntimeCursorWarp:request.argument];
            continue;
        }
        if (handlesRuntimeRequests) {
            if (_audio && _audio->Handle(request)) continue;
            if (_movies && _movies->Handle(request)) continue;
            if (_presentation && _presentation->Handle(request)) continue;
            if (request.operation == "dialog") {
                if (catSystem || softPal || artemis) {
                    [self requestRuntimePlatformDialog:request.argument authoredTextButtons:artemis];
                } else {
                    [self requestRuntimeDialog:request.argument];
                }
            }
            if (artemis && request.operation == "call_native") {
                engine_submit_platform_response(engine, "call_native", "result=");
            }
            if (artemis && request.operation == "purchase") {
                engine_submit_platform_response(engine, "purchase", "result=-1&title=&description=&price=&token="
                    "&error_response=-1&error_message=In%20App%20Billing%20is%20unavailable");
            }
            if ((catSystem || exhibit || majiro || systemC) && request.operation == "runtime_form") {
                [self requestRuntimeForm:request.argument];
            }
            if (majiro && request.operation == "majiro_save_preview") {
                [self publishMajiroFormPreview:request.argument];
            }
            if (majiro && request.operation == "majiro_window_menu") {
                NSString *source = [NSString stringWithUTF8String:request.argument.c_str()];
                if (source) {
                    const auto session = _sessionGeneration.load();
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (self->_sessionGeneration == session) {
                            [self->_channel invokeMethod:@"majiroWindowMenu"
                                              arguments:@{@"session": @(session), @"argument": source}];
                        }
                    });
                }
            }
            if (majiro && request.operation == "majiro_cursor_image") [self requestMajiroCursorImage:request.argument];
            if (majiro && request.operation == "majiro_capture_picture") [self requestGameScreenshot:YES];
            if (majiro && request.operation == "majiro_open_manual") [self requestMajiroManual:request.argument];
            if (majiro && request.operation == "runtime_window_on_top") {
                [self requestRuntimeWindowOnTop:request.argument];
            }
            if (exhibit && request.operation == "exhibit_shortcut_file") {
                [self requestExhibitShortcutFile:request.argument];
            }
            if (exhibit && request.operation == "runtime_display_settings") [self requestExhibitDisplaySettings];
            if (exhibit && request.operation == "runtime_screenshot_game") [self requestGameScreenshot:NO];
            if (softPal && request.operation == "softpal_file_dialog") [self requestSoftPalFile:request.argument];
            if (softPal && request.operation == "softpal_http_get") [self requestSoftPalHttp:request.argument];
            if (softPal && request.operation == "softpal_open_target") [self requestSoftPalTarget:request.argument];
            if (softPal && request.operation == "softpal_name_editor") {
                [self requestSoftPalNameEditor:request.argument];
            }
            if (softPal && request.operation == "softpal_stand_dialog") {
                [self requestSoftPalStandDialog:request.argument];
            }
            if (softPal && request.operation.compare(0, 15, "softpal_window_") == 0) {
                [self handleSoftPalWindowOperation:request.operation argument:request.argument];
            }
            if (request.operation == "text_input") [self requestTextInput:request.argument];
            if (majiro && request.operation == "majiro_message") [self requestMajiroMessage:request.argument];
            if (majiro && (request.operation == "majiro_external_load" || request.operation == "majiro_external_save" ||
                           request.operation == "majiro_export_text")) {
                [self requestMajiroFile:request];
            }
            if (_presentation && request.operation == "minori_select") [self requestMinoriChoice:request.argument];
            if (((systemNnn || exhibit || majiro) && request.operation == "runtime_open_url") ||
                (artemis && request.operation == "open_browser") ||
                (escude && request.operation == "escude.shell")) [self requestRuntimeUrl:request.argument];
            if (escude && request.operation == "escude.dialog") [self requestEscudeDialog:request.argument];
            if (escude && request.operation == "escude.caption") {
                [self requestRuntimeWindowTitle:[NSString stringWithUTF8String:request.argument.c_str()]];
            }
            if (siglus) [self handleSiglusRequest:request];
            if (yuris) [self handleYurisRequest:request];
            if (kaguya && request.operation == "runtime_popup_menu") {
                [self requestRuntimePopupMenu:request.argument];
            }
            if (((systemNnn || entisGls || majiro || kaguya || systemC || advhd || exhibit) &&
                 request.operation == "runtime_window_mode") || (nexas && request.operation == "window_mode")) {
                [self requestSessionWindowMode:request.argument];
            }
            if (((entisGls || majiro || kaguya || softPal || systemC || exhibit) && request.operation == "runtime_end") ||
                (escude && request.operation == "escude.end") || (yuris && request.operation == "yuris.end")) {
                [self failSession:nil];
                return;
            }
            if (((entisGls || majiro || visualArts) && request.operation == "runtime_cursor_visible") ||
                (softPal && request.operation == "softpal_cursor_visible") ||
                (nexas && request.operation == "cursor_visible")) {
                NSDictionary *cursor = @{
                    @"session": @(_sessionGeneration.load()), @"visible": @(request.argument != "visible=0"),
                };
                dispatch_async(dispatch_get_main_queue(), ^{
                    [self->_channel invokeMethod:@"cursorVisibility" arguments:cursor];
                });
            }
        }
    }
    if (_audio) _audio->Tick(delta);
    if (_movies) _movies->Tick(delta);
    if (_yurisFlash && _yurisFlash->Session()) {
        if (!_yurisFlash->Tick(delta)) {
            [self failYurisFlash:"result=error&message=flash_playback_failed"];
        } else if (!_yurisFlash->Paused()) {
            [_yurisFlashAudio fill:_yurisFlash->Session()];
        }
    }
    if (_presentation) {
        _presentation->Tick(delta);
        if (const auto overlay = _presentation->TakeOverlay()) [self publishOverlay:*overlay];
    }
    [self readFrame:engine];
}

- (CVPixelBufferRef)newOutputBuffer:(aether_frame_output_size)output {
    if (!output.width || !output.height) return nullptr;
    if (output.width != _poolSize.width || output.height != _poolSize.height || !_pool) {
        if (_pool) {
            CVPixelBufferPoolRelease(_pool);
            _pool = nullptr;
        }
        NSDictionary *attributes = @{
            (__bridge NSString *)kCVPixelBufferWidthKey: @(output.width),
            (__bridge NSString *)kCVPixelBufferHeightKey: @(output.height),
            (__bridge NSString *)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (__bridge NSString *)kCVPixelBufferIOSurfacePropertiesKey: @{},
            (__bridge NSString *)kCVPixelBufferMetalCompatibilityKey: @YES,
        };
        if (CVPixelBufferPoolCreate(nullptr, nullptr, (__bridge CFDictionaryRef)attributes, &_pool) !=
            kCVReturnSuccess) {
            [self failSession:@"Could not create the game frame buffer pool."];
            return nullptr;
        }
        _poolSize = output;
    }

    CVPixelBufferRef pixels = nullptr;
    NSDictionary *limit = @{(__bridge NSString *)kCVPixelBufferPoolAllocationThresholdKey: @3};
    if (CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            nullptr, _pool, (__bridge CFDictionaryRef)limit, &pixels) != kCVReturnSuccess) {
        return nullptr;
    }
    return pixels;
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
    uint64_t siglusTexture = 0;
    if (!presentingMovie && _runtime == "siglus" && _outputRenderer) {
        const auto *previous = _presentingSiglusTexture && !_refreshOutputFrame ? &_serial : nullptr;
        const auto status = routing::GetSiglusMetalFrame(engine, previous, &frame, &siglusTexture);
        if (status == AETHER_SIGLUS_METAL_WAITING) return;
        if (status != AETHER_SIGLUS_METAL_READY) siglusTexture = 0;
    }
    const auto validFrame = [&] {
        return frame.width && frame.height && frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888 &&
            (_runtime != "majiro" || frame.frame_serial != 0) && frame.width <= frame.stride_bytes / 4;
    };
    const auto readEngineFrame = [&] {
        frame = {};
        frame.struct_size = sizeof(frame);
        return engine_get_frame_desc(engine, &frame) == ENGINE_RESULT_OK;
    };
    if ((!presentingMovie && !siglusTexture && !readEngineFrame()) || !validFrame()) return;

    const uint64_t kirikiriTexture = _kirikiriMetal && _runtime == "kirikiri" && !presentingMovie
        ? routing::KirikiriMetalFrameTexture(engine, frame)
        : 0;
    const uint64_t artemisTexture = _session.ArtemisMetalEnabled() && _runtime == "artemis" && !presentingMovie
        ? routing::ArtemisMetalFrameTexture(engine, frame)
        : 0;
    const BOOL presentingKirikiriTexture = kirikiriTexture != 0;
    const BOOL presentingArtemisTexture = artemisTexture != 0;
    const auto flashRevision = _yurisFlash && !presentingMovie ? _yurisFlash->Revision() : 0;
    if (!_refreshOutputFrame && _serial && _serial == frame.frame_serial && _presentingMovie == presentingMovie &&
        _presentingKirikiriTexture == presentingKirikiriTexture && _presentingArtemisTexture == presentingArtemisTexture &&
        _presentingSiglusTexture == (siglusTexture != 0) &&
        _presentedYurisFlashRevision == flashRevision) return;

    const auto outputPlan = [&] {
        return aether_frame_output_make_plan({frame.width, frame.height}, _outputResolution,
                                             _outputViewport, _outputSampling);
    };
    auto plan = outputPlan();
    auto pixels = [self newOutputBuffer:plan.output];
    if (!pixels) return;
    const bool kirikiriPresented = kirikiriTexture && routing::PresentKirikiriMetalFrame(kirikiriTexture, pixels, plan);
    const bool artemisPresented = artemisTexture && routing::PresentArtemisMetalFrame(artemisTexture, pixels, plan);
    const bool siglusPresented = siglusTexture && routing::PresentSiglusMetalFrame(
        siglusTexture, _outputRenderer.get(), pixels, plan);
    if (siglusTexture && !siglusPresented) {
        if (!readEngineFrame() || !validFrame()) {
            CVPixelBufferRelease(pixels);
            return;
        }
        plan = outputPlan();
        if (plan.output.width != CVPixelBufferGetWidth(pixels) || plan.output.height != CVPixelBufferGetHeight(pixels)) {
            CVPixelBufferRelease(pixels);
            pixels = [self newOutputBuffer:plan.output];
            if (!pixels) return;
        }
    }
    if (!kirikiriPresented && !artemisPresented && !siglusPresented) {
        if (!presentingMovie) {
            _rgba.resize(static_cast<size_t>(frame.stride_bytes) * frame.height);
            const bool read = kirikiriTexture
                ? routing::ReadKirikiriMetalFrame(kirikiriTexture, _rgba.data(), _rgba.size(), frame.stride_bytes)
                : engine_read_frame_rgba(engine, _rgba.data(), _rgba.size()) == ENGINE_RESULT_OK;
            if (!read) {
                CVPixelBufferRelease(pixels);
                return;
            }
            if (_yurisFlash) _yurisFlash->Composite(_rgba.data(), frame);
            rgba = _rgba.data();
        }
        const aether_frame_output_source source{rgba, static_cast<size_t>(frame.stride_bytes) * frame.height,
            frame.stride_bytes, {frame.width, frame.height}};
        if (!aether_frame_output_apple_render(_outputRenderer.get(), &source, pixels, plan, true)) {
            CVPixelBufferRelease(pixels);
            return;
        }
    } else if (kirikiriPresented && !_presentingKirikiriTexture) {
        NSLog(@"Aether KiriKiri Metal frame presented (%ux%u)", frame.width, frame.height);
    } else if (artemisPresented && !_presentingArtemisTexture) {
        NSLog(@"Aether Artemis Metal frame presented (%ux%u)", frame.width, frame.height);
    } else if (siglusPresented && !_presentingSiglusTexture) {
        NSLog(@"Aether Siglus Metal frame presented (%ux%u)", frame.width, frame.height);
    }

    const auto output = plan.output;
    const bool resized = frame.width != _width || frame.height != _height ||
        output.width != _presentedOutputSize.width || output.height != _presentedOutputSize.height;
    _width = frame.width;
    _height = frame.height;
    _presentedOutputSize = output;
    _refreshOutputFrame = false;
    _serial = frame.frame_serial;
    _presentingMovie = presentingMovie;
    _presentingKirikiriTexture = presentingKirikiriTexture;
    _presentingArtemisTexture = presentingArtemisTexture;
    _presentingSiglusTexture = siglusPresented;
    _presentedYurisFlashRevision = flashRevision;
    [self publishFrame:pixels];
    bool enhancementActive = false;
    if (_frameEnhancementRequested) {
        if (kirikiriPresented) enhancementActive = routing::KirikiriMetalFrameEnhancementActive();
        else if (artemisPresented) enhancementActive = routing::ArtemisMetalFrameEnhancementActive();
        else enhancementActive = aether_frame_output_apple_enhancement_active(_outputRenderer.get());
    }
    const bool enhancementChanged = _frameEnhancementRequested && _lastFrameEnhancementActive != enhancementActive;
    if (enhancementChanged) _lastFrameEnhancementActive = enhancementActive;
    const auto session = _sessionGeneration.load();
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self->_sessionGeneration != session) return;
        [self->_textures textureFrameAvailable:self->_textureId];
        if (resized) {
            [self->_channel invokeMethod:@"frameSize" arguments:@{
                @"width": @(frame.width), @"height": @(frame.height),
                @"outputWidth": @(output.width), @"outputHeight": @(output.height),
            }];
        }
        if (enhancementChanged) {
            [self->_channel invokeMethod:@"frameEnhancementStatus" arguments:@{
                @"session": @(session), @"status": enhancementActive ? @"active" : @"fallback",
            }];
        }
    });
}

@end
