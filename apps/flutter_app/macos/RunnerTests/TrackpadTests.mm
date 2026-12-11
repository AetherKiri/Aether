#import <XCTest/XCTest.h>
#import "../Runner/AetherWheelEvents.h"

namespace {
constexpr CGScrollPhase NoScrollPhase = static_cast<CGScrollPhase>(0);

NSEvent *Scroll(CGScrollPhase phase, CGMomentumScrollPhase momentum, int y, int x = 0) {
    CGEventRef cg = CGEventCreateScrollWheelEvent(nullptr, kCGScrollEventUnitPixel, 2, y, x);
    CGEventSetIntegerValueField(cg, kCGScrollWheelEventScrollPhase, phase);
    CGEventSetIntegerValueField(cg, kCGScrollWheelEventMomentumPhase, momentum);
    NSEvent *event = [NSEvent eventWithCGEvent:cg];
    CFRelease(cg);
    return event;
}
}

@interface TrackpadTests : XCTestCase
@end

@implementation TrackpadTests

- (void)testPanUnitsAndMomentum {
    AetherWheelEvents wheel;
    wheel.pan(Scroll(kCGScrollPhaseBegan, kCGMomentumScrollPhaseNone, 0));
    auto sample = wheel.pan(Scroll(kCGScrollPhaseChanged, kCGMomentumScrollPhaseNone, 15, -5));
    XCTAssertTrue(sample.has_value());
    if (!sample) return;
    XCTAssertEqual(sample->x, static_cast<float>(-0.15));
    // KiriKiri truncates this delta after multiplying it by 120.
    XCTAssertEqual(static_cast<int>(sample->y * 120), 53);

    wheel.pan(Scroll(kCGScrollPhaseEnded, kCGMomentumScrollPhaseNone, 0));
    auto momentum = wheel.pan(Scroll(NoScrollPhase, kCGMomentumScrollPhaseContinue, -7));
    XCTAssertTrue(momentum.has_value());
    if (momentum) XCTAssertEqual(momentum->y, static_cast<float>(-0.21));

    wheel.interruptMomentum();
    XCTAssertFalse(wheel.pan(Scroll(NoScrollPhase, kCGMomentumScrollPhaseContinue, 2)).has_value());
}

- (void)testCancelledGestureAndLostFocusRequireAFreshPan {
    AetherWheelEvents wheel;
    const auto start = Scroll(kCGScrollPhaseBegan, kCGMomentumScrollPhaseNone, 0);
    const auto changed = Scroll(kCGScrollPhaseChanged, kCGMomentumScrollPhaseNone, 3);
    const auto inertia = Scroll(NoScrollPhase, kCGMomentumScrollPhaseContinue, 2);
    wheel.pan(start);
    XCTAssertTrue(wheel.pan(Scroll(kCGScrollPhaseCancelled, kCGMomentumScrollPhaseNone, -3)).has_value());
    XCTAssertFalse(wheel.pan(inertia).has_value());
    wheel.pan(start);
    XCTAssertTrue(wheel.pan(changed).has_value());
    wheel.cancelPan();
    XCTAssertFalse(wheel.pan(changed).has_value());
    XCTAssertFalse(wheel.pan(inertia).has_value());
    wheel.pan(start);
    XCTAssertTrue(wheel.pan(changed).has_value());
}

@end
