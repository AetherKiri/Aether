import Foundation
#if os(iOS)
import Flutter
import UIKit
private typealias RenpyView = UIView
#else
import AppKit
import FlutterMacOS
private typealias RenpyView = NSView
#endif

final class RenpyPlayback: NSObject, FlutterPlatformViewFactory {
  static let channelName = "aether/renpy_player"
  private let messenger: FlutterBinaryMessenger
  private let resolveLocation: ([String: String]) throws -> URL?
  private let preparations = DispatchQueue(label: "org.github.krkr2.flutter.renpy", qos: .userInitiated)
  private weak var activeView: RenpyPlatformView?

  #if os(iOS)
  private let makeSaveSession: () -> RuntimePlayback.DedicatedSaveSession

  init(messenger: FlutterBinaryMessenger, resolveLocation: @escaping ([String: String]) throws -> URL?,
       makeSaveSession: @escaping () -> RuntimePlayback.DedicatedSaveSession) {
    self.messenger = messenger
    self.resolveLocation = resolveLocation
    self.makeSaveSession = makeSaveSession
    super.init()
    registerAvailability()
  }
  #else
  init(messenger: FlutterBinaryMessenger, resolveLocation: @escaping ([String: String]) throws -> URL?) {
    self.messenger = messenger
    self.resolveLocation = resolveLocation
    super.init()
    registerAvailability()
  }
  #endif

  private func registerAvailability() {
    FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger).setMethodCallHandler { call, result in
      if call.method == "available" { result(aether_renpy_flutter_available()) }
      else { result(FlutterMethodNotImplemented) }
    }
  }

  #if os(iOS)
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
    makeView(frame, id: viewId, args: args)
  }
  #else
  func createArgsCodec() -> (FlutterMessageCodec & NSObjectProtocol)? {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withViewIdentifier viewId: Int64, arguments args: Any?) -> NSView {
    makeView(.zero, id: viewId, args: args)
  }
  #endif

  private func makeView(_ frame: CGRect, id: Int64, args: Any?) -> RenpyPlatformView {
    let view = RenpyPlatformView(frame: frame, channel: FlutterMethodChannel(
      name: "\(Self.channelName)/\(id)", binaryMessenger: messenger))
    let arguments = args as? [String: String]
    let prepare: () -> Void = { [weak view, preparations, resolveLocation] in
      view?.prepare(on: preparations) {
        guard let arguments else { return nil }
        return try resolveLocation(arguments)
      }
    }
    #if os(iOS)
    view.reserve(makeSaveSession(), allowAutomaticSync: arguments?["directPlayback"] != "true", then: prepare)
    #else
    prepare()
    #endif
    activeView = view
    return view
  }

  func finish() { activeView?.close() }
}

private final class RenpyPlatformView: RenpyView {
  private struct Session {
    let game: AppleGameGrant
    let sdk: String
    let manifest: URL
    #if os(iOS)
    func saves() throws -> URL {
      let data = try Data(contentsOf: manifest)
      guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let path = fields["saves"] as? String, path.hasPrefix("/") else {
        throw Failure(code: "session_unavailable")
      }
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    #endif
  }

  private struct Failure: LocalizedError {
    let code: String
    var errorDescription: String? { code }
  }

  private let channel: FlutterMethodChannel
  private var session: Session?
  private var handle: UnsafeMutableRawPointer?
  private var timer: Timer?
  private var phase = "preparing"
  private var failure: String?
  private var paused = false
  private var lastState = Date.distantPast
  #if os(macOS)
  private var tracking: NSTrackingArea?
  private var marked = ""
  #else
  private var activeTouch: UITouch?
  private let inactiveInputView = UIView(frame: .zero)
  #endif
  private var imePoint: CGPoint?

  #if os(iOS)
  private var saveSession: RuntimePlayback.DedicatedSaveSession?
  private var preparingOn: DispatchQueue?
  private var allowAutomaticSync = true

  fileprivate func reserve(_ session: RuntimePlayback.DedicatedSaveSession, allowAutomaticSync: Bool,
                           then prepare: @escaping () -> Void) {
    self.saveSession = session
    self.allowAutomaticSync = allowAutomaticSync
    session.reserve { [weak self] error in
      guard let self, self.phase == "preparing" else { return }
      if let error { self.fail(error) } else { prepare() }
    }
  }
  #endif

  init(frame: CGRect, channel: FlutterMethodChannel) {
    self.channel = channel
    super.init(frame: frame)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterMethodNotImplemented)
        return
      }
      switch call.method {
      case "state":
        var state = ["phase": self.phase]
        if let failure = self.failure { state["error"] = failure }
        result(state)
      case "setPaused":
        self.setPaused(call.arguments as? Bool == true)
        result(nil)
      case "input":
        if self.sendControlInput(call.arguments) {
          result(nil)
        } else {
          result(FlutterError(code: "invalid_input", message: nil, details: nil))
        }
      case "close":
        self.close()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  fileprivate func prepare(on preparations: DispatchQueue, resolveLocation: @escaping () throws -> URL?) {
    #if os(iOS)
    preparingOn = preparations
    #endif
    preparations.async { [weak self] in
      guard self != nil else { return }
      do {
        guard let url = try resolveLocation() else { throw Failure(code: "invalid_project") }
        let session = try Self.prepare(url)
        #if os(iOS)
        let saves = try session.saves()
        #endif
        DispatchQueue.main.async { [weak self] in
          guard let self, self.phase == "preparing" else { return }
          #if os(iOS)
          self.preparingOn = nil
          self.saveSession?.prepare(runtime: "renpy", grant: session.game, savedata: saves,
                                    allowAutomaticSync: self.allowAutomaticSync, onSyncing: { [weak self] in
            if self?.phase == "preparing" { self?.phase = "syncing" }
          }) { [weak self] error in
            guard let self, self.phase == "syncing" || self.phase == "preparing" else { return }
            if let error { self.fail(error); return }
            self.phase = "preparing"
            self.session = session
            self.startIfAttached()
          }
          #else
          self.session = session
          self.startIfAttached()
          #endif
        }
      } catch {
        DispatchQueue.main.async { self?.fail((error as? Failure)?.code ?? "invalid_project") }
      }
    }
  }

  required init?(coder: NSCoder) { fatalError("Ren'Py must be created by its view factory") }

  deinit {
    channel.setMethodCallHandler(nil)
    releaseSession()
  }

  private static func prepare(_ url: URL) throws -> Session {
    let game = AppleGameGrant(url)
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let user = support.appendingPathComponent("Aether ONS Preview", isDirectory: true)
    #if os(iOS)
    let library = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Games", isDirectory: true)
    #else
    let library = support.appendingPathComponent("Games", isDirectory: true)
    #endif
    var coordinationError: NSError?
    var launch: [String: String]?
    NSFileCoordinator().coordinate(readingItemAt: game.url, options: [], error: &coordinationError) { readable in
      guard let reply = aether_renpy_prepare_launch(readable.path, user.path, library.path) else { return }
      defer { free(reply) }
      launch = try? JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8)) as? [String: String]
    }
    if let error = launch?["error"] { throw Failure(code: error) }
    guard coordinationError == nil, let sdk = launch?["sdk"], let manifest = launch?["manifest"] else {
      throw Failure(code: "session_unavailable")
    }
    return Session(game: game, sdk: sdk, manifest: URL(fileURLWithPath: manifest))
  }

  #if os(iOS)
  override func didMoveToWindow() {
    super.didMoveToWindow()
    startIfAttached()
  }
  #else
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    startIfAttached()
  }
  #endif

  private func startIfAttached() {
    guard phase == "preparing", let session, window != nil, !bounds.isEmpty else { return }
    phase = "loading"
    let parent = UInt64(UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
    let bootstrap = session.manifest.deletingLastPathComponent().appendingPathComponent("embedded.py")
    let greenlet = URL(fileURLWithPath: session.sdk).appendingPathComponent("lib/python3.12/site-packages")
    var error: UnsafeMutablePointer<CChar>?
    #if os(iOS)
    handle = aether_renpy_native_open(parent, session.sdk, session.manifest.path, bootstrap.path, greenlet.path, &error)
    #else
    handle = aether_renpy_appkit_open(parent, session.sdk, session.manifest.path, bootstrap.path, greenlet.path, &error)
    #endif
    defer { free(error) }
    guard handle != nil else {
      fail(error.map { String(cString: $0) } ?? "session_unavailable")
      return
    }
    let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  #if os(iOS)
  override func layoutSubviews() {
    super.layoutSubviews()
    updateNativeBounds()
  }
  #else
  override func layout() {
    super.layout()
    updateNativeBounds()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    DispatchQueue.main.async { [weak self] in self?.updateNativeBounds() }
  }
  #endif

  private func updateNativeBounds() {
    startIfAttached()
    if let handle { aether_renpy_native_rect(handle, 0, 0, 1, 1) }
  }

  private func tick() {
    guard !paused || phase == "loading", let handle, let session else { return }
    guard aether_renpy_native_step(handle) else {
      fail("session_unavailable")
      return
    }
    let now = Date()
    if now.timeIntervalSince(lastState) < 0.08 { return }
    lastState = now
    let stateURL = session.manifest.deletingLastPathComponent().appendingPathComponent("state.json")
    guard let data = try? Data(contentsOf: stateURL),
          let state = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
    switch state["phase"] as? String {
    case "ready":
      let ime = state["ime"] as? [Double]
      #if os(iOS)
      let hadIME = imePoint != nil
      #endif
      imePoint = ime?.count == 2 ? CGPoint(x: ime![0], y: ime![1]) : nil
      #if os(iOS)
      if hadIME != (imePoint != nil) { reloadInputViews() }
      #endif
      if phase == "loading" {
        guard aether_renpy_native_is_embedded(handle) else { fail("session_unavailable"); return }
        phase = "ready"
        if paused { aether_renpy_native_pause(handle, true) }
        else { focusGame() }
      }
    case "exited":
      close()
    case "error":
      fail(state["error"] as? String ?? "session_unavailable")
    default:
      break
    }
  }

  private func setPaused(_ value: Bool) {
    guard paused != value else { return }
    paused = value
    if let handle, phase == "ready" { aether_renpy_native_pause(handle, value) }
    if value {
      #if os(iOS)
      activeTouch = nil
      resignFirstResponder()
      #else
      inputContext?.discardMarkedText()
      #endif
    } else if phase == "ready" {
      focusGame()
    }
  }

  private func focusGame() {
    #if os(iOS)
    becomeFirstResponder()
    #else
    window?.makeFirstResponder(self)
    #endif
  }

  private func fail(_ message: String) {
    guard phase != "closed" else { return }
    close()
    failure = message
    phase = "error"
  }

  fileprivate func close() {
    guard phase != "closed" else { return }
    phase = "closed"
    #if os(iOS)
    resignFirstResponder()
    #endif
    releaseSession()
  }

  private func releaseSession() {
    timer?.invalidate()
    timer = nil
    if let handle {
      self.handle = nil
      aether_renpy_native_close(handle)
    }
    #if os(iOS)
    if let session = saveSession {
      // Keep the reservation while a cancelled preparation can still write the shared game cache.
      if let preparingOn { preparingOn.async { session.close() } } else { session.close() }
      saveSession = nil
    }
    #endif
    session = nil
  }

  private func send(_ event: [String: Any]) {
    guard phase == "ready", !paused, let handle,
          let data = try? JSONSerialization.data(withJSONObject: event),
          let json = String(data: data, encoding: .utf8) else { return }
    aether_renpy_native_input(handle, json)
  }

  private static let controlKeys: Set<String> = [
    "left", "up", "down", "right", "space", "enter", "escape", "backspace", "f5", "f9"
  ]

  private func sendControlInput(_ arguments: Any?) -> Bool {
    guard let event = arguments as? [String: Any] else { return false }
    switch event["type"] as? String {
    case "key":
      guard let key = event["key"] as? String, Self.controlKeys.contains(key),
            let pressed = event["pressed"] as? Bool else { return false }
      var input: [String: Any] = ["type": "key", "key": key, "pressed": pressed]
      if key == "space" && pressed { input["text"] = " " }
      send(input)
    case "text":
      guard let text = event["text"] as? String, !text.isEmpty else { return false }
      send(["type": "text", "text": text])
    default:
      return false
    }
    return true
  }

  #if os(macOS)
  override var acceptsFirstResponder: Bool { true }
  override var isFlipped: Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect],
                              owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  private func pointer(_ event: NSEvent, button: Int? = nil, pressed: Bool = false) {
    guard !bounds.isEmpty else { return }
    let point = convert(event.locationInWindow, from: nil)
    var value: [String: Any] = [
      "type": button == nil ? "move" : "button", "x": point.x / bounds.width, "y": point.y / bounds.height
    ]
    if let button {
      value["button"] = button
      value["pressed"] = pressed
    }
    send(value)
  }

  override func mouseMoved(with event: NSEvent) { pointer(event) }
  override func mouseDragged(with event: NSEvent) { pointer(event) }
  override func rightMouseDragged(with event: NSEvent) { pointer(event) }
  override func otherMouseDragged(with event: NSEvent) { pointer(event) }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    pointer(event, button: 1, pressed: true)
  }
  override func mouseUp(with event: NSEvent) { pointer(event, button: 1) }
  override func rightMouseDown(with event: NSEvent) { pointer(event, button: 3, pressed: true) }
  override func rightMouseUp(with event: NSEvent) { pointer(event, button: 3) }
  override func otherMouseDown(with event: NSEvent) { pointer(event, button: 2, pressed: true) }
  override func otherMouseUp(with event: NSEvent) { pointer(event, button: 2) }
  override func scrollWheel(with event: NSEvent) {
    guard event.scrollingDeltaY != 0 else { return }
    let button = event.scrollingDeltaY > 0 ? 4 : 5
    pointer(event, button: button, pressed: true)
    pointer(event, button: button)
  }

  private static let keys: [UInt16: String] = [
    36: "enter", 48: "tab", 49: "space", 51: "backspace", 53: "esc",
    54: "meta", 55: "meta", 56: "shift", 58: "alt", 59: "ctrl", 60: "shift", 61: "alt", 62: "ctrl",
    76: "enter", 96: "f5", 97: "f6", 98: "f7", 99: "f3", 100: "f8", 101: "f9",
    103: "f11", 109: "f10", 111: "f12", 115: "home", 116: "pgup", 117: "delete",
    118: "f4", 119: "end", 120: "f2", 121: "pgdn", 122: "f1",
    123: "left", 124: "right", 125: "down", 126: "up"
  ]

  private func modifiers(_ flags: NSEvent.ModifierFlags) -> Int {
    (flags.contains(.shift) ? 3 : 0) | (flags.contains(.control) ? 192 : 0) |
      (flags.contains(.option) ? 768 : 0) | (flags.contains(.command) ? 3072 : 0)
  }

  private func key(_ event: NSEvent, pressed: Bool, text: String) {
    let name = Self.keys[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased() ?? ""
    guard !name.isEmpty else { return }
    send(["type": "key", "key": name, "pressed": pressed, "repeat": event.isARepeat,
          "text": text, "mod": modifiers(event.modifierFlags)])
  }

  override func keyDown(with event: NSEvent) {
    if imePoint != nil && !event.modifierFlags.contains(.command) {
      key(event, pressed: true, text: "")
      interpretKeyEvents([event])
    } else {
      key(event, pressed: true, text: event.characters ?? "")
    }
  }

  override func keyUp(with event: NSEvent) { key(event, pressed: false, text: "") }

  override func flagsChanged(with event: NSEvent) {
    let flags: [String: NSEvent.ModifierFlags] = ["shift": .shift, "alt": .option, "ctrl": .control, "meta": .command]
    guard let name = Self.keys[event.keyCode], let flag = flags[name] else { return }
    send(["type": "key", "key": name, "pressed": event.modifierFlags.contains(flag),
          "mod": modifiers(event.modifierFlags)])
  }

  private func plainText(_ value: Any) -> String {
    (value as? NSAttributedString)?.string ?? (value as? String ?? "")
  }

  func insertText(_ value: Any, replacementRange: NSRange) {
    unmarkText()
    send(["type": "text", "text": plainText(value)])
  }

  func setMarkedText(_ value: Any, selectedRange: NSRange, replacementRange: NSRange) {
    marked = plainText(value)
    send(["type": "composition", "text": marked, "start": selectedRange.location, "length": selectedRange.length])
  }

  func unmarkText() {
    guard !marked.isEmpty else { return }
    marked = ""
    send(["type": "composition", "text": "", "start": 0, "length": 0])
  }

  func hasMarkedText() -> Bool { !marked.isEmpty }
  func markedRange() -> NSRange { NSRange(location: marked.isEmpty ? NSNotFound : 0, length: marked.utf16.count) }
  func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
  func characterIndex(for point: NSPoint) -> Int { 0 }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    let point = imePoint ?? .zero
    let rect = NSRect(x: point.x * bounds.width, y: point.y * bounds.height, width: 1, height: 1)
    return window?.convertToScreen(convert(rect, to: nil)) ?? .zero
  }
  override func doCommand(by selector: Selector) {}
  #else
  override var canBecomeFirstResponder: Bool { true }
  override var inputView: UIView? { imePoint == nil ? inactiveInputView : nil }

  private func pointer(_ touch: UITouch, pressed: Bool? = nil) {
    guard !bounds.isEmpty else { return }
    let point = touch.location(in: self)
    var event: [String: Any] = [
      "type": pressed == nil ? "move" : "button", "x": point.x / bounds.width,
      "y": point.y / bounds.height, "touch": true
    ]
    if let pressed {
      event["button"] = 1
      event["pressed"] = pressed
    }
    send(event)
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard activeTouch == nil, let touch = touches.first else { return }
    activeTouch = touch
    pointer(touch, pressed: true)
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    if let activeTouch, touches.contains(activeTouch) { pointer(activeTouch) }
  }

  private func finishTouch(_ touches: Set<UITouch>) {
    guard let activeTouch, touches.contains(activeTouch) else { return }
    pointer(activeTouch, pressed: false)
    self.activeTouch = nil
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finishTouch(touches) }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finishTouch(touches) }

  private func keys(_ presses: Set<UIPress>, pressed: Bool) {
    for press in presses {
      guard let key = press.key else { continue }
      let name = renpyHardwareKeyName(key.keyCode, characters: key.charactersIgnoringModifiers)
      let flags = key.modifierFlags
      let mod = (flags.contains(.shift) ? 3 : 0) | (flags.contains(.control) ? 192 : 0) |
        (flags.contains(.alternate) ? 768 : 0) | (flags.contains(.command) ? 3072 : 0)
      send(["type": "key", "key": name, "pressed": pressed, "mod": mod,
            "text": imePoint == nil && pressed ? key.characters : ""])
    }
  }

  override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    keys(presses, pressed: true)
    if imePoint != nil { super.pressesBegan(presses, with: event) }
  }

  override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    keys(presses, pressed: false)
    if imePoint != nil { super.pressesEnded(presses, with: event) }
  }

  override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
    keys(presses, pressed: false)
    if imePoint != nil { super.pressesCancelled(presses, with: event) }
  }

  var hasText: Bool { true }
  func insertText(_ text: String) { send(["type": "text", "text": text]) }
  func deleteBackward() {
    send(["type": "key", "key": "backspace", "pressed": true])
    send(["type": "key", "key": "backspace", "pressed": false])
  }
  #endif
}

#if os(iOS)
private let renpyHardwareKeyNames: [UIKeyboardHIDUsage: String] = [
  // These keys carry no characters. SDL names preserve independent presses and releases.
  .keyboardLeftControl: "LCTRL", .keyboardRightControl: "RCTRL",
  .keyboardLeftShift: "LSHIFT", .keyboardRightShift: "RSHIFT",
  .keyboardLeftAlt: "LALT", .keyboardRightAlt: "RALT",
  .keyboardLeftGUI: "LGUI", .keyboardRightGUI: "RGUI",
  .keyboardReturnOrEnter: "enter", .keyboardEscape: "esc", .keyboardDeleteOrBackspace: "backspace",
  .keyboardTab: "tab", .keyboardSpacebar: "space", .keyboardHome: "home", .keyboardPageUp: "pgup",
  .keyboardDeleteForward: "delete", .keyboardEnd: "end", .keyboardPageDown: "pgdn",
  .keyboardRightArrow: "right", .keyboardLeftArrow: "left", .keyboardDownArrow: "down", .keyboardUpArrow: "up",
]

func renpyHardwareKeyName(_ usage: UIKeyboardHIDUsage, characters: String) -> String {
  if let name = renpyHardwareKeyNames[usage] { return name }
  if (58...69).contains(usage.rawValue) { return "f\(usage.rawValue - 57)" }
  return characters.lowercased()
}

extension RenpyPlatformView: FlutterPlatformView, UIKeyInput {
  func view() -> UIView { self }
}
#else
extension RenpyPlatformView: NSTextInputClient {}
#endif
