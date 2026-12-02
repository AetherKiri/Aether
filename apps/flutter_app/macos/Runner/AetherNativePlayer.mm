#import "AetherNativePlayer.h"

#import <AppKit/AppKit.h>
#import <CoreVideo/CoreVideo.h>

#include "aether/native_host/launch_router.h"
#include "aether/native_host/runtime_session.h"

#include <algorithm>
#include <chrono>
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

// A selected folder outside the sandbox can be revisited on later launches.
class GameFolder {
public:
    explicit GameFolder(NSDictionary *arguments) {
        NSString *path = arguments[@"path"];
        NSString *savedBookmark = arguments[@"bookmark"];
        if (![path isKindOfClass:NSString.class] || path.length == 0) {
            return;
        }
        location_ = [NSURL fileURLWithPath:path isDirectory:YES];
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

    ~GameFolder() {
        [scoped_ stopAccessingSecurityScopedResource];
    }

    GameFolder(const GameFolder &) = delete;
    GameFolder &operator=(const GameFolder &) = delete;
    NSURL *location() const { return location_; }

private:
    NSURL *location_ = nil;
    NSURL *scoped_ = nil;
};

routing::LaunchRoute ResolveGame(NSURL *location) {
    routing::LaunchRequest request;
    request.source = routing::LaunchSource::Direct;
    request.path = location.fileSystemRepresentation;
    request.host = routing::HostPreference::Native;
    const auto &sessions = routing::RegisterProviders();
    const routing::LaunchCapabilities capabilities{
        routing::RegisteredLaunchProviders(), sessions, {}, true};
    const routing::LaunchEnvironment environment{aether::game_detection::DiskFiles(), capabilities, {}, {}, {}};
    return routing::ResolveLaunch(environment, request);
}

FlutterError *RouteError(const routing::LaunchRoute &route) {
    return PlayerError([NSString stringWithFormat:@"The Flutter preview cannot play this game (%s: %s).",
        route.runtime.c_str(), routing::LaunchReasonName(route.reason)]);
}

} // namespace

@implementation AetherNativePlayer {
    __weak NSObject<FlutterTextureRegistry> *_textures;
    FlutterMethodChannel *_channel;
    int64_t _textureId;

    // The serial queue owns the engine, clock, pool, and input dispatch.
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    std::unique_ptr<GameFolder> _folder;
    aether::native_host::RuntimeSession _session;
    Clock::time_point _lastTick;
    Clock::time_point _startupDeadline;
    BOOL _active;
    BOOL _pausedByUser;
    BOOL _started;
    uint64_t _serial;

    uint32_t _width;
    uint32_t _height;
    CVPixelBufferPoolRef _pool;
    std::vector<uint8_t> _rgba;

    // Flutter acquires its own reference on the raster thread.
    NSLock *_frameLock;
    CVPixelBufferRef _frame;
}

+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
    AetherNativePlayer *player = [[AetherNativePlayer alloc] init];
    NSObject<FlutterTextureRegistry> *textures = registrar.textures;
    player->_textures = textures;
    player->_channel = [FlutterMethodChannel methodChannelWithName:@"aether/runtime_player"
                                                   binaryMessenger:registrar.messenger];
    player->_queue = dispatch_queue_create("org.github.krkr2.runtime-player", DISPATCH_QUEUE_SERIAL);
    player->_frameLock = [[NSLock alloc] init];
    player->_active = YES;
    [registrar addMethodCallDelegate:player channel:player->_channel];

    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    [notifications addObserver:player selector:@selector(activityChanged:)
                           name:NSApplicationDidBecomeActiveNotification object:NSApp];
    [notifications addObserver:player selector:@selector(activityChanged:)
                           name:NSApplicationDidResignActiveNotification object:NSApp];
    [notifications addObserver:player selector:@selector(terminate:)
                           name:NSApplicationWillTerminateNotification object:NSApp];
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
    if ([call.method isEqualToString:@"loadShell"]) {
        result([NSUserDefaults.standardUserDefaults stringForKey:@"AstryxShell"]);
    } else if ([call.method isEqualToString:@"saveShell"] &&
               [call.arguments isKindOfClass:NSString.class]) {
        [NSUserDefaults.standardUserDefaults setObject:call.arguments forKey:@"AstryxShell"];
        result(nil);
    } else if ([call.method isEqualToString:@"openExternalUrl"]) {
        NSString *value = [call.arguments isKindOfClass:NSString.class] ? call.arguments : nil;
        NSURL *url = value ? [NSURL URLWithString:value] : nil;
        result(@([url.scheme isEqualToString:@"https"] && url.host.length > 0 &&
                 [NSWorkspace.sharedWorkspace openURL:url]));
    } else if ([call.method isEqualToString:@"chooseFolder"]) {
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.title = NSLocalizedString(@"Import", nil);
        panel.canChooseDirectories = YES;
        panel.canChooseFiles = NO;
        panel.allowsMultipleSelection = NO;
        void (^complete)(NSModalResponse) = ^(NSModalResponse response) {
            NSURL *location = response == NSModalResponseOK ? panel.URL : nil;
            if (!location) {
                result(nil);
                return;
            }
            NSError *error = nil;
            NSData *bookmark = [location bookmarkDataWithOptions:NSURLBookmarkCreationWithSecurityScope
                            includingResourceValuesForKeys:nil relativeToURL:nil error:&error];
            [location stopAccessingSecurityScopedResource];
            NSString *path = location.path;
            if (!bookmark || !path) {
                result(PlayerError(error.localizedDescription ?: @"Could not save access to the game folder."));
                return;
            }
            result(@{@"path": path, @"bookmark": [bookmark base64EncodedStringWithOptions:0]});
        };
        if (NSWindow *window = NSApp.keyWindow) {
            [panel beginSheetModalForWindow:window completionHandler:complete];
        } else {
            [panel beginWithCompletionHandler:complete];
        }
    } else if ([call.method isEqualToString:@"inspect"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
        NSDictionary *arguments = call.arguments;
        dispatch_async(_queue, ^{
            GameFolder folder(arguments);
            NSURL *location = folder.location();
            if (!location || !aether::game_detection::DiskFiles().DirectoryExists(location.fileSystemRepresentation)) {
                Complete(result, PlayerError(@"Choose a readable game folder."));
                return;
            }
            const auto route = ResolveGame(location);
            if (route.host != routing::LaunchHost::Native) {
                Complete(result, RouteError(route));
                return;
            }
            Complete(result, @{
                @"title": location.lastPathComponent ?: @"Game",
                @"runtime": [NSString stringWithUTF8String:route.runtime.c_str()] ?: @""
            });
        });
    } else if ([call.method isEqualToString:@"open"] &&
               [call.arguments isKindOfClass:NSDictionary.class]) {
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

- (void)open:(NSDictionary *)arguments result:(FlutterResult)result {
    [self closeSession];
    auto folder = std::make_unique<GameFolder>(arguments);
    NSURL *location = folder->location();
    if (!location || !aether::game_detection::DiskFiles().DirectoryExists(location.fileSystemRepresentation)) {
        Complete(result, PlayerError(@"The game folder is unavailable. Import it again to renew access."));
        return;
    }
    const auto route = ResolveGame(location);
    NSLog(@"Aether launch runtime=%s host=%s reason=%s", route.runtime.c_str(),
          routing::LaunchHostName(route.host), routing::LaunchReasonName(route.reason));
    if (route.host != routing::LaunchHost::Native) {
        Complete(result, RouteError(route));
        return;
    }

    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *root = [files URLsForDirectory:NSApplicationSupportDirectory
                                inDomains:NSUserDomainMask].firstObject;
    NSURL *appStorage = [root URLByAppendingPathComponent:@"Aether ONS Preview" isDirectory:YES];
    NSURL *cache = [appStorage URLByAppendingPathComponent:@"cache" isDirectory:YES];
    NSURL *storage = appStorage;
    if (route.runtime == "system3") {
        NSURL *game = [NSURL fileURLWithFileSystemRepresentation:route.root.c_str()
                                                    isDirectory:YES relativeToURL:nil];
        storage = [game URLByAppendingPathComponent:@"savedata" isDirectory:YES];
    }
    NSError *error = nil;
    if (![files createDirectoryAtURL:cache withIntermediateDirectories:YES
                         attributes:nil error:&error]) {
        Complete(result, PlayerError(error.localizedDescription));
        return;
    }

    NSString *storagePath = storage.path;
    NSString *cachePath = cache.path;
    NSString *font = [NSBundle.mainBundle pathForResource:@"aetherkiri-runtime-cjk" ofType:@"otf"];
    if (font.length == 0) {
        Complete(result, PlayerError(@"The bundled runtime font is missing."));
        return;
    }

    engine_create_desc_t description{};
    description.struct_size = sizeof(description);
    description.api_version = ENGINE_API_VERSION;
    description.writable_path_utf8 = storagePath.UTF8String;
    description.cache_path_utf8 = cachePath.UTF8String;
    if (_session.Create(description) != ENGINE_RESULT_OK) {
        Complete(result, PlayerError(EngineError(nullptr)));
        return;
    }

    auto engine = _session.handle();
    engine_option_t runtime{};
    runtime.key_utf8 = "runtime";
    runtime.value_utf8 = route.engine_option.c_str();
    engine_option_t defaultFont{};
    defaultFont.key_utf8 = "default_font";
    defaultFont.value_utf8 = font.UTF8String;
    if (engine_set_option(engine, &runtime) != ENGINE_RESULT_OK ||
        engine_set_option(engine, &defaultFont) != ENGINE_RESULT_OK ||
        engine_open_game_async(engine, route.entry.c_str(),
                               route.startup_script.empty() ? nullptr : route.startup_script.c_str()) != ENGINE_RESULT_OK) {
        FlutterError *failure = PlayerError(EngineError(engine));
        [self closeSession];
        Complete(result, failure);
        return;
    }

    _folder = std::move(folder);
    _lastTick = Clock::now();
    _startupDeadline = _lastTick + std::chrono::seconds(30);
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, NSEC_PER_SEC / 60, NSEC_PER_MSEC);
    __weak AetherNativePlayer *player = self;
    dispatch_source_set_event_handler(_timer, ^{ [player tick]; });
    Complete(result, @{@"textureId": @(_textureId)});
    dispatch_resume(_timer);
}

- (void)closeSession {
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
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
    _started = NO;
    _pausedByUser = NO;
    _serial = 0;
    _width = 0;
    _height = 0;
}

- (void)failSession:(NSString *)message {
    NSLog(@"Aether session ended: %@", message);
    [self closeSession];
    dispatch_async(dispatch_get_main_queue(), ^{ [self->_channel invokeMethod:@"ended" arguments:message]; });
}

- (BOOL)isPaused {
    return !_active || _pausedByUser;
}

- (BOOL)updatePauseFrom:(BOOL)wasPaused {
    if (!_started || wasPaused == [self isPaused]) {
        return YES;
    }
    _lastTick = Clock::now();
    const auto engine = _session.handle();
    return ([self isPaused] ? engine_pause(engine) : engine_resume(engine)) == ENGINE_RESULT_OK;
}

- (void)activityChanged:(NSNotification *)notification {
    const BOOL active = [notification.name isEqualToString:NSApplicationDidBecomeActiveNotification];
    dispatch_async(_queue, ^{
        const BOOL wasPaused = [self isPaused];
        self->_active = active;
        [self updatePauseFrom:wasPaused];
    });
}

- (void)terminate:(NSNotification *)notification {
    dispatch_sync(_queue, ^{ [self closeSession]; });
    if (_textureId != 0) {
        [_textures unregisterTexture:_textureId];
    }
}

- (void)sendInput:(NSDictionary *)input {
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
    event.x = [input[@"x"] doubleValue];
    event.y = [input[@"y"] doubleValue];
    event.delta_y = [input[@"scroll"] doubleValue];
    event.button = [input[@"button"] intValue];
    event.pointer_id = [input[@"pointer"] intValue];
    if ([input[@"cancelled"] boolValue]) {
        event.modifiers = ENGINE_INPUT_MODIFIER_POINTER_CANCEL;
    }
    engine_send_input(_session.handle(), &event);
}

- (void)tick {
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
        if ([self isPaused]) {
            engine_pause(engine);
        }
    }
    if ([self isPaused]) {
        return;
    }

    const auto now = Clock::now();
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(now - _lastTick).count();
    _lastTick = now;
    if (engine_tick(engine, static_cast<uint32_t>(std::min<int64_t>(elapsed, 100))) != ENGINE_RESULT_OK) {
        [self failSession:EngineError(engine)];
        return;
    }
    [self readFrame:engine];
}

- (void)readFrame:(engine_handle_t)engine {
    engine_frame_desc_t frame{};
    frame.struct_size = sizeof(frame);
    if (engine_get_frame_desc(engine, &frame) != ENGINE_RESULT_OK ||
        frame.width == 0 || frame.height == 0 ||
        frame.pixel_format != ENGINE_PIXEL_FORMAT_RGBA8888 ||
        frame.stride_bytes < static_cast<size_t>(frame.width) * 4 ||
        (_serial && _serial == frame.frame_serial)) {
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
    _rgba.resize(static_cast<size_t>(frame.stride_bytes) * frame.height);
    if (engine_read_frame_rgba(engine, _rgba.data(), _rgba.size()) != ENGINE_RESULT_OK ||
        CVPixelBufferLockBaseAddress(pixels, 0) != kCVReturnSuccess) {
        CVPixelBufferRelease(pixels);
        return;
    }
    auto *destination = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(pixels));
    const size_t destinationStride = CVPixelBufferGetBytesPerRow(pixels);
    for (uint32_t y = 0; y < frame.height; ++y) {
        const uint8_t *src = _rgba.data() + static_cast<size_t>(y) * frame.stride_bytes;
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
