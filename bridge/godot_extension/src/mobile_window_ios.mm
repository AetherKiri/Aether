#include "mobile_window.h"
#include "mobile_playback.h"
#import <UIKit/UIKit.h>
#import <AVKit/AVKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <objc/runtime.h>

static void MobileOnUI(dispatch_block_t block) {
    if ([NSThread isMainThread]) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}

// Override only the controller instance hosting Godot. A child SDL controller
// must not bring the status bar or home indicator back over a running game.
static const char FullscreenKey = 0;
static const char DarkBackgroundKey = 0;
static BOOL MobileFullscreen(id controller, SEL selector) {
    return [objc_getAssociatedObject(controller, &FullscreenKey) boolValue];
}
static UIStatusBarStyle MobileStatusStyle(id controller, SEL selector) {
    return [objc_getAssociatedObject(controller, &DarkBackgroundKey) boolValue]
        ? UIStatusBarStyleLightContent : UIStatusBarStyleDarkContent;
}
static UIViewController *MobileStatusChild(id controller, SEL selector) { return nil; }
static BOOL MobileInstallPreferences(Class subclass) {
    const struct { SEL selector; IMP implementation; const char *types; } methods[] = {
        {@selector(prefersStatusBarHidden), (IMP)MobileFullscreen, "B@:"},
        {@selector(prefersHomeIndicatorAutoHidden), (IMP)MobileFullscreen, "B@:"},
        {@selector(preferredStatusBarStyle), (IMP)MobileStatusStyle, "q@:"},
        {@selector(childViewControllerForStatusBarHidden), (IMP)MobileStatusChild, "@@:"},
        {@selector(childViewControllerForStatusBarStyle), (IMP)MobileStatusChild, "@@:"},
        {@selector(childViewControllerForHomeIndicatorAutoHidden), (IMP)MobileStatusChild, "@@:"},
    };
    BOOL changed = NO;
    for (const auto& method : methods) {
        if (class_getMethodImplementation(subclass, method.selector) == method.implementation) continue;
        // Godot's viewDidAppear can replace methods on this very subclass.
        // Reinstall on our subclass only; never mutate UIKit/Godot base classes.
        class_replaceMethod(subclass, method.selector, method.implementation, method.types);
        changed = YES;
    }
    return changed;
}
static Class MobileControllerClass(Class base) {
    NSString *name = [@"AetherMobile_" stringByAppendingString:NSStringFromClass(base)];
    Class subclass = NSClassFromString(name);
    if (!subclass) {
        subclass = objc_allocateClassPair(base, name.UTF8String, 0);
        MobileInstallPreferences(subclass);
        objc_registerClassPair(subclass);
    }
    return subclass;
}

@interface AetherPiPView : UIView
@end
@implementation AetherPiPView
+ (Class)layerClass { return AVSampleBufferDisplayLayer.class; }
@end

@interface AetherMobileWindowHost : NSObject <AVPictureInPictureControllerDelegate, AVPictureInPictureSampleBufferPlaybackDelegate> {
    aetherkiri::MobilePlayback _playback;
    engine_handle_t _engine;
    CFTimeInterval _lastFrameTime;
}
@property(nonatomic, weak) UIView *gameView;
@property(nonatomic, weak) UIViewController *controller;
@property(nonatomic) Class originalControllerClass;
@property(nonatomic, strong) AetherPiPView *sourceView;
@property(nonatomic, strong) AVPictureInPictureController *pip;
@property(nonatomic, strong) NSTimer *captureTimer;
@property(nonatomic) BOOL gameActive;
@property(nonatomic) BOOL darkBackground;
@property(nonatomic) BOOL enabled;
@property(nonatomic) BOOL playing;
@property(nonatomic) BOOL closed;
@property(nonatomic, copy) NSString *audioCategory;
@property(nonatomic, copy) NSString *audioMode;
@property(nonatomic) AVAudioSessionCategoryOptions audioOptions;
- (void)configureGame:(BOOL)active enabled:(BOOL)enabled darkBackground:(BOOL)dark;
- (void)restoreController;
- (void)capture;
- (void)bindEngine:(engine_handle_t)engine;
- (void)detachEngine:(engine_handle_t)engine;
- (BOOL)ownsLifecycle;
- (BOOL)setRuntimePlaying:(BOOL)playing;
- (void)enqueuePixels:(CVPixelBufferRef)pixels;
- (void)close;
@end

static NSHashTable<AetherMobileWindowHost *> *MobileHosts;

@implementation AetherMobileWindowHost
- (instancetype)init {
    if ((self = [super init])) {
        _playing = YES;
        if (!MobileHosts) MobileHosts = [NSHashTable weakObjectsHashTable];
        [MobileHosts addObject:self];
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(willResign:) name:UIApplicationWillResignActiveNotification object:nil];
        [center addObserver:self selector:@selector(didBecomeActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
        [center addObserver:self selector:@selector(didEnterBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [center addObserver:self selector:@selector(audioInterrupted:) name:AVAudioSessionInterruptionNotification object:nil];
    }
    return self;
}
- (BOOL)installController {
    UIViewController *controller = self.gameView.window.rootViewController;
    if (!controller) return NO;
    if (self.controller == controller) {
        Class subclass = MobileControllerClass(self.originalControllerClass);
        return object_getClass(controller) == subclass && MobileInstallPreferences(subclass);
    }
    [self restoreController];
    self.controller = controller;
    self.originalControllerClass = object_getClass(controller);
    Class subclass = MobileControllerClass(self.originalControllerClass);
    MobileInstallPreferences(subclass);
    object_setClass(controller, subclass);
    return YES;
}
- (void)restoreController {
    if (self.controller && object_getClass(self.controller) == MobileControllerClass(self.originalControllerClass)) {
        object_setClass(self.controller, self.originalControllerClass);
        objc_setAssociatedObject(self.controller, &FullscreenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self.controller, &DarkBackgroundKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self.controller setNeedsStatusBarAppearanceUpdate];
        [self.controller setNeedsUpdateOfHomeIndicatorAutoHidden];
    }
}
- (void)updateFullscreen {
    const BOOL repaired = [self installController];
    if (!self.controller) return;
    NSNumber *previous = objc_getAssociatedObject(self.controller, &FullscreenKey);
    NSNumber *previousDark = objc_getAssociatedObject(self.controller, &DarkBackgroundKey);
    if (!repaired && previous && previous.boolValue == self.gameActive && previousDark && previousDark.boolValue == self.darkBackground) return;
    objc_setAssociatedObject(self.controller, &FullscreenKey, @(self.gameActive), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(self.controller, &DarkBackgroundKey, @(self.darkBackground), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [self.controller setNeedsStatusBarAppearanceUpdate];
    [self.controller setNeedsUpdateOfHomeIndicatorAutoHidden];
}
- (void)preparePiP {
    if (self.pip || ![AVPictureInPictureController isPictureInPictureSupported]) return;
    UIWindow *window = self.gameView.window;
    if (!window) return;
    self.sourceView = [[AetherPiPView alloc] initWithFrame:window.bounds];
    self.sourceView.userInteractionEnabled = NO;
    self.sourceView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    // Keep the sample layer in the window while the game renders in front.
    // AVKit uses this layer as the source of its standard PiP transition.
    [window insertSubview:self.sourceView atIndex:0];
    AVSampleBufferDisplayLayer *layer = (AVSampleBufferDisplayLayer *)self.sourceView.layer;
    layer.videoGravity = AVLayerVideoGravityResizeAspect;
    CMTimebaseRef timebase = nil;
    if (CMTimebaseCreateWithSourceClock(kCFAllocatorDefault, CMClockGetHostTimeClock(), &timebase) == noErr) {
        CMTimebaseSetTime(timebase, CMClockGetTime(CMClockGetHostTimeClock()));
        CMTimebaseSetRate(timebase, 1.0);
        layer.controlTimebase = timebase;
        CFRelease(timebase);
    }
    AVPictureInPictureControllerContentSource *source = [[AVPictureInPictureControllerContentSource alloc]
        initWithSampleBufferDisplayLayer:layer playbackDelegate:self];
    self.pip = [[AVPictureInPictureController alloc] initWithContentSource:source];
    self.pip.delegate = self;
    self.pip.requiresLinearPlayback = YES;
}
- (BOOL)ownsLifecycle { return self.gameActive && self.enabled && _playback.Supported(); }
- (BOOL)setRuntimePlaying:(BOOL)playing {
    if (playing) {
        NSError *error = nil;
        [AVAudioSession.sharedInstance setActive:YES error:&error];
        if (error) {
            NSLog(@"[AetherPiP] Audio resume: %@", error.localizedDescription);
            return NO;
        }
    }
    return _playback.Play(playing);
}
- (void)bindEngine:(engine_handle_t)engine {
    if (_engine != engine) _playback.Unbind(UIApplication.sharedApplication.applicationState == UIApplicationStateActive);
    _engine = engine;
    if (self.gameActive && self.enabled) _playback.Bind(engine);
}
- (void)detachEngine:(engine_handle_t)engine {
    if (_engine != engine) return;
    [self.captureTimer invalidate]; self.captureTimer = nil;
    [self.pip stopPictureInPicture];
    _playback.Unbind(UIApplication.sharedApplication.applicationState == UIApplicationStateActive); _engine = nullptr;
}
- (void)startCaptureTimer {
    [self.captureTimer invalidate];
    self.captureTimer = nil;
    if (!self.gameActive || !self.enabled || !self.pip) return;
    const UIApplicationState state = UIApplication.sharedApplication.applicationState;
    if (state == UIApplicationStateActive) {
        // Prime AVKit once. willResign refreshes the preview for the handoff.
        // Periodic drawViewHierarchy on the main thread interrupts gameplay.
        [self capture];
        return;
    }
    if (state != UIApplicationStateBackground ||
        !(self.pip.isPictureInPictureActive && self.playing && [self ownsLifecycle])) return;
    _lastFrameTime = CACurrentMediaTime();
    __weak AetherMobileWindowHost *weakSelf = self;
    self.captureTimer = [NSTimer timerWithTimeInterval:1.0/20.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf capture];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.captureTimer forMode:NSRunLoopCommonModes];
}
- (void)configureGame:(BOOL)active enabled:(BOOL)enabled darkBackground:(BOOL)dark {
    if (self.closed) return;
    if (self.gameActive == active && self.enabled == enabled && self.darkBackground == dark && self.controller &&
        self.controller == self.gameView.window.rootViewController &&
        (!(active && enabled) || self.pip)) {
        [self updateFullscreen];
        return;
    }
    if (active && enabled && !(self.gameActive && self.enabled)) self.playing = YES;
    self.gameActive = active;
    self.darkBackground = dark;
    self.enabled = enabled;
    if (active && enabled) _playback.Bind(_engine);
    else if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) _playback.Unbind();
    else _playback.Play(false);
    [self updateFullscreen];
    if (active && enabled) {
        [self preparePiP];
        if (self.pip && !self.audioCategory) {
            AVAudioSession *audio = AVAudioSession.sharedInstance;
            self.audioCategory = audio.category;
            self.audioMode = audio.mode;
            self.audioOptions = audio.categoryOptions;
            NSError *error = nil;
            [audio setCategory:AVAudioSessionCategoryPlayback mode:AVAudioSessionModeDefault
                options:AVAudioSessionCategoryOptionMixWithOthers error:&error];
            if (!error) [audio setActive:YES error:&error];
            if (error) NSLog(@"[AetherPiP] Audio session: %@", error.localizedDescription);
        }
    }
    self.pip.canStartPictureInPictureAutomaticallyFromInline = active && enabled;
    [self.pip invalidatePlaybackState];
    if (!active || !enabled) {
        [self.pip stopPictureInPicture];
        [(AVSampleBufferDisplayLayer *)self.sourceView.layer flushAndRemoveImage];
        if (self.audioCategory) {
            [AVAudioSession.sharedInstance setCategory:self.audioCategory mode:self.audioMode
                options:self.audioOptions error:nil];
            self.audioCategory = nil;
        }
    }
    [self startCaptureTimer];
}
- (void)capture {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground && [self ownsLifecycle]) {
        if (!self.pip.isPictureInPictureActive || !self.playing) return;
        const double now = CACurrentMediaTime();
        bool fresh = false;
        if (!_playback.Advance(now - _lastFrameTime, fresh)) {
            _playback.Play(false);
            self.playing = NO;
            [self.captureTimer invalidate]; self.captureTimer = nil;
            [self.pip invalidatePlaybackState];
            NSLog(@"[AetherPiP] Background runtime stopped; return to the game to continue");
            return;
        }
        _lastFrameTime = now;
        if (!fresh) return;
        const auto& frame = _playback.Frame();
        const double scale = MIN(1.0, 960.0 / MAX(frame.width, frame.height));
        const size_t width = MAX(1u, uint32_t(frame.width * scale));
        const size_t height = MAX(1u, uint32_t(frame.height * scale));
        CVPixelBufferRef pixels = nil;
        NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
        if (CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
            (__bridge CFDictionaryRef)attributes, &pixels) != kCVReturnSuccess) return;
        CVPixelBufferLockBaseAddress(pixels, 0);
        auto *dst = static_cast<uint8_t *>(CVPixelBufferGetBaseAddress(pixels));
        const auto pitch = CVPixelBufferGetBytesPerRow(pixels);
        const auto *src = _playback.Pixels();
        for (size_t y = 0; y < height; ++y) for (size_t x = 0; x < width; ++x) {
            const auto *in = src + (y * frame.height / height) * frame.stride_bytes + (x * frame.width / width) * 4;
            auto *out = dst + y * pitch + x * 4;
            out[0] = in[2]; out[1] = in[1]; out[2] = in[0]; out[3] = 255;
        }
        CVPixelBufferUnlockBaseAddress(pixels, 0);
        [self enqueuePixels:pixels];
        CVPixelBufferRelease(pixels);
        return;
    }
    // Unsupported providers retain the existing preview. Do not call Godot,
    // UIKit snapshots, texture readback or arbitrary provider ticks in background.
    if (!self.gameActive || !self.enabled || !self.sourceView || self.pip.isPictureInPictureActive ||
        UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    UIWindow *window = self.gameView.window;
    if (!window || window.bounds.size.width < 1 || window.bounds.size.height < 1) return;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.opaque = YES;
    format.scale = MIN(1.0, 960.0 / MAX(window.bounds.size.width, window.bounds.size.height));
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:window.bounds format:format];
    __block BOOL drawn = NO;
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        drawn = [window drawViewHierarchyInRect:window.bounds afterScreenUpdates:NO];
    }];
    if (!drawn || !image.CGImage) return;
    size_t width = CGImageGetWidth(image.CGImage), height = CGImageGetHeight(image.CGImage);
    CVPixelBufferRef pixels = nil;
    NSDictionary *attributes = @{(id)kCVPixelBufferCGImageCompatibilityKey: @YES,
        (id)kCVPixelBufferCGBitmapContextCompatibilityKey: @YES,
        (id)kCVPixelBufferIOSurfacePropertiesKey: @{}};
    if (CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA,
        (__bridge CFDictionaryRef)attributes, &pixels) != kCVReturnSuccess) return;
    CVPixelBufferLockBaseAddress(pixels, 0);
    CGColorSpaceRef color = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pixels), width, height, 8,
        CVPixelBufferGetBytesPerRow(pixels), color, kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst);
    if (context) {
        CGContextDrawImage(context, CGRectMake(0, 0, width, height), image.CGImage);
        CGContextRelease(context);
    }
    CGColorSpaceRelease(color);
    CVPixelBufferUnlockBaseAddress(pixels, 0);
    if (context) [self enqueuePixels:pixels];
    CVPixelBufferRelease(pixels);
}
- (void)enqueuePixels:(CVPixelBufferRef)pixels {
    CMVideoFormatDescriptionRef description = nil;
    CMSampleBufferRef sample = nil;
    CMSampleTimingInfo timing = {kCMTimeInvalid, CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid};
    if (CMVideoFormatDescriptionCreateForImageBuffer(kCFAllocatorDefault, pixels, &description) == noErr &&
        CMSampleBufferCreateReadyWithImageBuffer(kCFAllocatorDefault, pixels, description, &timing, &sample) == noErr) {
        CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(sample, true);
        CFDictionarySetValue((CFMutableDictionaryRef)CFArrayGetValueAtIndex(attachments, 0),
            kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue);
        AVSampleBufferDisplayLayer *layer = (AVSampleBufferDisplayLayer *)self.sourceView.layer;
        if (layer.status == AVQueuedSampleBufferRenderingStatusFailed) [layer flush];
        if (layer.readyForMoreMediaData) [layer enqueueSampleBuffer:sample];
        CFRelease(sample);
    }
    if (description) CFRelease(description);
}
- (void)willResign:(NSNotification *)notification {
    [self capture];
    [self.captureTimer invalidate];
    self.captureTimer = nil;
    if ([self ownsLifecycle]) {
        if (!_playback.Enter()) {
            self.playing = NO;
            [self.pip invalidatePlaybackState];
            NSLog(@"[AetherPiP] Runtime could not enter CPU background playback");
        }
    }
}
- (void)didEnterBackground:(NSNotification *)notification {
    if ([self ownsLifecycle] && _playback.Entered() && self.pip.isPictureInPictureActive) {
        if (![self setRuntimePlaying:self.playing]) self.playing = NO;
        [self.pip invalidatePlaybackState];
    }
    [self startCaptureTimer];
}
- (void)audioInterrupted:(NSNotification *)notification {
    if ([notification.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] != AVAudioSessionInterruptionTypeBegan) return;
    if ([self ownsLifecycle] && UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        _playback.Play(false); self.playing = NO;
        [self.captureTimer invalidate]; self.captureTimer = nil;
        [self.pip invalidatePlaybackState];
    }
}
- (void)didBecomeActive:(NSNotification *)notification {
    [self.captureTimer invalidate]; self.captureTimer = nil;
    if (_playback.Supported() && !_playback.Restore()) NSLog(@"[AetherPiP] Runtime foreground restore failed");
    if (!self.gameActive || !self.enabled) _playback.Unbind();
    [self updateFullscreen];
    self.playing = YES;
    [self.pip invalidatePlaybackState];
    [self.pip stopPictureInPicture];
    [self.sourceView.superview sendSubviewToBack:self.sourceView];
    [self startCaptureTimer];
}
- (void)pictureInPictureControllerDidStartPictureInPicture:(AVPictureInPictureController *)controller {
    if ([self ownsLifecycle] && _playback.Entered() && UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        if (![self setRuntimePlaying:self.playing]) self.playing = NO;
        [controller invalidatePlaybackState];
    }
    [self startCaptureTimer];
}
- (void)pictureInPictureControllerWillStartPictureInPicture:(AVPictureInPictureController *)controller {
    // Explicit PiP entry can precede willResign.
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [self capture];
    [self.sourceView.superview bringSubviewToFront:self.sourceView];
}
- (void)pictureInPictureController:(AVPictureInPictureController *)controller failedToStartPictureInPictureWithError:(NSError *)error {
    [self.sourceView.superview sendSubviewToBack:self.sourceView];
    NSLog(@"[AetherPiP] Failed to start: %@", error.localizedDescription);
}
- (void)pictureInPictureControllerDidStopPictureInPicture:(AVPictureInPictureController *)controller {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) _playback.Play(false);
    [self.captureTimer invalidate]; self.captureTimer = nil;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) [self startCaptureTimer];
    [self.sourceView.superview sendSubviewToBack:self.sourceView];
}
- (void)pictureInPictureControllerWillStopPictureInPicture:(AVPictureInPictureController *)controller {
    [self.captureTimer invalidate]; self.captureTimer = nil;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) _playback.Play(false);
}
- (void)pictureInPictureController:(AVPictureInPictureController *)controller restoreUserInterfaceForPictureInPictureStopWithCompletionHandler:(void (^)(BOOL))completion {
    // AVKit brings the same scene back. Its game remains loaded and resumes
    // through the normal application-active notification.
    completion(self.gameActive && !self.closed);
}
- (void)pictureInPictureController:(AVPictureInPictureController *)controller setPlaying:(BOOL)playing {
    self.playing = playing;
    if ([self ownsLifecycle] && _playback.Entered() && UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        if (![self setRuntimePlaying:playing]) self.playing = NO;
    }
    [self startCaptureTimer];
    [controller invalidatePlaybackState];
}
- (BOOL)pictureInPictureControllerIsPlaybackPaused:(AVPictureInPictureController *)controller { return !self.playing; }
- (CMTimeRange)pictureInPictureControllerTimeRangeForPlayback:(AVPictureInPictureController *)controller {
    return CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity);
}
- (void)pictureInPictureController:(AVPictureInPictureController *)controller didTransitionToRenderSize:(CMVideoDimensions)size {}
- (void)pictureInPictureController:(AVPictureInPictureController *)controller skipByInterval:(CMTime)interval completionHandler:(void (^)(void))completion { completion(); }
- (void)close {
    [self configureGame:NO enabled:NO darkBackground:self.darkBackground];
    self.closed = YES;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [MobileHosts removeObject:self];
    _playback.Unbind(UIApplication.sharedApplication.applicationState == UIApplicationStateActive);
    _engine = nullptr;
    self.pip.delegate = nil;
    self.pip = nil;
    [self.sourceView removeFromSuperview];
    self.sourceView = nil;
    [self restoreController];
}
@end

void *aether_mobile_window_open(uint64_t native_view) {
    __block void *handle = nullptr;
    MobileOnUI(^{
        UIView *view = (__bridge UIView *)(void *)native_view;
        if (!view) return;
        AetherMobileWindowHost *host = [AetherMobileWindowHost new];
        host.gameView = view;
        handle = (__bridge_retained void *)host;
    });
    return handle;
}
bool aether_mobile_window_is_ipad() {
    __block BOOL isPad = NO;
    MobileOnUI(^{ isPad = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad; });
    return isPad;
}
void aether_mobile_window_configure(void *handle, bool active, bool enabled, bool dark) {
    MobileOnUI(^{ [(__bridge AetherMobileWindowHost *)handle configureGame:active enabled:enabled darkBackground:dark]; });
}
bool aether_mobile_window_supported(void *handle) {
    __block BOOL supported = NO;
    MobileOnUI(^{ supported = [AVPictureInPictureController isPictureInPictureSupported]; });
    return supported;
}
bool aether_mobile_window_in_pip(void *handle) {
    __block BOOL active = NO;
    MobileOnUI(^{ active = ((__bridge AetherMobileWindowHost *)handle).pip.isPictureInPictureActive; });
    return active;
}
void aether_mobile_window_close(void *handle) {
    MobileOnUI(^{
        AetherMobileWindowHost *host = (__bridge_transfer AetherMobileWindowHost *)handle;
        [host close];
    });
}

void aether_mobile_window_set_engine(void *handle, engine_handle_t engine) {
    MobileOnUI(^{ [(__bridge AetherMobileWindowHost *)handle bindEngine:engine]; });
}
void aether_mobile_window_detach_engine(engine_handle_t engine) {
    if (!engine) return;
    MobileOnUI(^{ for (AetherMobileWindowHost *host in MobileHosts.allObjects) [host detachEngine:engine]; });
}
bool aether_mobile_window_handles_lifecycle(void *handle) {
    __block BOOL owns = NO;
    MobileOnUI(^{ owns = [(__bridge AetherMobileWindowHost *)handle ownsLifecycle]; });
    return owns;
}
