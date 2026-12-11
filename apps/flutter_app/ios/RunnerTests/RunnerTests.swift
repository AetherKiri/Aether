import UIKit
import XCTest
@testable import Runner

final class RunnerTests: XCTestCase {
  func testRenpyHardwareKeyNames() {
    let modifiers: [(UIKeyboardHIDUsage, String)] = [
      (.keyboardLeftControl, "LCTRL"), (.keyboardRightControl, "RCTRL"),
      (.keyboardLeftShift, "LSHIFT"), (.keyboardRightShift, "RSHIFT"),
      (.keyboardLeftAlt, "LALT"), (.keyboardRightAlt, "RALT"),
      (.keyboardLeftGUI, "LGUI"), (.keyboardRightGUI, "RGUI"),
    ]
    for (usage, name) in modifiers {
      XCTAssertEqual(renpyHardwareKeyName(usage, characters: ""), name)
    }
    XCTAssertEqual(renpyHardwareKeyName(.keyboardDeleteOrBackspace, characters: ""), "backspace")
    XCTAssertEqual(renpyHardwareKeyName(.keyboardF9, characters: ""), "f9")
    XCTAssertEqual(renpyHardwareKeyName(.keyboardA, characters: "A"), "a")
  }
}
