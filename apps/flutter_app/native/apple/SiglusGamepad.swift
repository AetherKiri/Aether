import Foundation
import GameController

// The playback owner serializes these calls. A virtual key may be held by
// the keyboard, an on-screen button and multiple physical devices at once.
@objc(AetherSiglusKeyState)
final class SiglusKeyState: NSObject {
  private struct Source: Hashable {
    let device: Int
    let control: Int
  }

  @objc static let defaults: [Int] = [
    13, 27, 32, 17, 9, 0, 27, 0, 0, 33, 34, 38, 40, 37, 39, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  ]
  private static let preferencesKey = "SiglusGamepadBindings"
  private static let keyboardDevice = -1
  private static let virtualDevice = -2
  private let emit: (Int32, Bool, Int32) -> Void
  private var held: [Source: [Int32]] = [:]
  private var counts: [Int32: Int] = [:]
  // A deflected controller direction stays suppressed until it returns to neutral.
  private var controllerDirections: [Source: Bool] = [:]

  @objc private(set) var bindings: [Int]

  @objc(initWithEmitter:)
  init(emit: @escaping (Int32, Bool, Int32) -> Void) {
    self.emit = emit
    bindings = Self.validBindings(UserDefaults.standard.array(forKey: Self.preferencesKey)) ?? Self.defaults
  }

  @objc func saveBindings(_ values: [Int]) {
    guard let valid = Self.validBindings(values) else { return }
    releaseAll()
    bindings = valid
    UserDefaults.standard.set(valid, forKey: Self.preferencesKey)
  }

  private static func validBindings(_ values: [Any]?) -> [Int]? {
    guard let bindings = values as? [Int], bindings.count == defaults.count,
          bindings.allSatisfy({ (0...255).contains($0) }) else { return nil }
    return bindings
  }

  @objc func keyboard(_ key: Int32, down: Bool, modifiers: Int32) {
    change(Source(device: Self.keyboardDevice, control: Int(key)), keys: [key], down: down, modifiers: modifiers)
  }

  @objc func button(device: Int, control: Int, button: Int, down: Bool) {
    guard bindings.indices.contains(button) else { return }
    let raw = Int32(0x200 + button)
    let key = Int32(bindings[button])
    // Deliver the raw key last so the VM records the controller input family.
    change(Source(device: device, control: control), keys: key == 0 ? [raw] : [key, raw], down: down)
  }

  @objc func controllerAxis(device: Int, axis: Int, value: Float, negative: Int, positive: Int,
                            enabled: Bool, blocked: Bool) {
    for (index, target) in [negative, positive].enumerated() {
      let control = 32 + axis * 2 + index
      let source = Source(device: device, control: control)
      let magnitude = value * (index == 0 ? -1 : 1)
      let pressThreshold: Float = 0.55
      let releaseThreshold: Float = 0.35
      if magnitude < releaseThreshold {
        controllerDirections.removeValue(forKey: source)
      } else if magnitude >= pressThreshold || controllerDirections[source] != nil {
        controllerDirections[source] = blocked || controllerDirections[source] == true
      }
      guard enabled, !blocked, controllerDirections[source] != true else { continue }
      let threshold = held[source] == nil ? pressThreshold : releaseThreshold
      button(device: device, control: control, button: target, down: magnitude >= threshold)
    }
  }

  @objc func virtualButton(_ button: Int, down: Bool) {
    self.button(device: Self.virtualDevice, control: button, button: button, down: down)
  }

  @objc func releaseVirtual() { releaseDevice(Self.virtualDevice) }

  @objc func releaseDevice(_ device: Int) {
    for source in controllerDirections.keys.filter({ $0.device == device }) {
      controllerDirections.removeValue(forKey: source)
    }
    for source in held.keys.filter({ $0.device == device }) {
      change(source, keys: [], down: false)
    }
  }

  @objc func releasePhysical() {
    for source in controllerDirections.keys {
      controllerDirections[source] = true
    }
    for source in held.keys.filter({ $0.device >= 0 }) {
      change(source, keys: [], down: false)
    }
  }

  @objc func releaseAll() {
    for key in counts.keys { emit(key, false, 0) }
    held.removeAll()
    counts.removeAll()
  }

  private func change(_ source: Source, keys: [Int32], down: Bool, modifiers: Int32 = 0) {
    let active: [Int32]
    if down {
      guard held[source] == nil else { return }
      held[source] = keys
      active = keys
    } else {
      guard let keys = held.removeValue(forKey: source) else { return }
      active = keys
    }
    for key in active {
      let count = counts[key, default: 0]
      let next = count + (down ? 1 : -1)
      counts[key] = next == 0 ? nil : next
      if count == 0 || next == 0 { emit(key, down, modifiers) }
    }
  }
}

// UIKit and AppKit playback attach only for an active Siglus session. These
// callbacks and notification handlers use the system controller's main queue.
@objc(AetherSiglusControllerMonitor)
final class SiglusControllerMonitor: NSObject {
  private struct Connection {
    let id: Int
    let name: String
    let buttons: [GCControllerButtonInput]
    let stick: GCControllerDirectionPad?
  }

  private let onButton: (Int, Int, Bool) -> Void
  private let onAxis: (Int, Int, Float) -> Void
  private let onDisconnect: (Int) -> Void
  private var connections: [ObjectIdentifier: Connection] = [:]
  private var nextID = 0
  private var observers: [NSObjectProtocol] = []

  @objc(initWithButton:axis:disconnect:)
  init(button: @escaping (Int, Int, Bool) -> Void, axis: @escaping (Int, Int, Float) -> Void,
       disconnect: @escaping (Int) -> Void) {
    onButton = button
    onAxis = axis
    onDisconnect = disconnect
    super.init()
    let notifications = NotificationCenter.default
    observers = [
      notifications.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] note in
        if let controller = note.object as? GCController { self?.connect(controller) }
      },
      notifications.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] note in
        if let controller = note.object as? GCController { self?.disconnect(ObjectIdentifier(controller)) }
      },
    ]
    for controller in GCController.controllers() { connect(controller) }
  }

  deinit { stop() }

  @objc var deviceNames: [String] {
    connections.values.sorted { $0.id < $1.id }.map(\.name)
  }

  @objc func stop() {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers.removeAll()
    for key in Array(connections.keys) { disconnect(key) }
  }

  private static func deliverEvent(_ event: @escaping () -> Void) {
    // GCController defaults to the main queue. Forward an event already there
    // before a later Flutter modal update can reach the playback queue.
    if Thread.isMainThread {
      event()
      return
    }
    DispatchQueue.main.async(execute: event)
  }

  private func connect(_ controller: GCController) {
    let key = ObjectIdentifier(controller)
    guard connections[key] == nil else { return }
    var buttons: [(Int, GCControllerButtonInput?)]
    let stick: GCControllerDirectionPad?
    if let pad = controller.extendedGamepad {
      buttons = [
        (0, pad.buttonA), (1, pad.buttonB), (2, pad.buttonX), (3, pad.buttonY),
        (4, pad.buttonOptions), (6, pad.buttonMenu),
        (7, pad.leftThumbstickButton), (8, pad.rightThumbstickButton),
        (9, pad.leftShoulder), (10, pad.rightShoulder),
        (11, pad.dpad.up), (12, pad.dpad.down), (13, pad.dpad.left), (14, pad.dpad.right),
        (21, pad.leftTrigger), (22, pad.rightTrigger),
      ]
      if #available(iOS 14.0, macOS 11.0, *) {
        buttons += [
          (5, pad.buttonHome), (16, pad.buttons[GCInputXboxPaddleOne]),
          (17, pad.buttons[GCInputXboxPaddleTwo]), (18, pad.buttons[GCInputXboxPaddleThree]),
          (19, pad.buttons[GCInputXboxPaddleFour]), (20, pad.buttons[GCInputDualShockTouchpadButton]),
        ]
      }
      if #available(iOS 15.0, macOS 12.0, *) { buttons.append((15, pad.buttons[GCInputButtonShare])) }
      stick = pad.leftThumbstick
    } else if let pad = controller.microGamepad {
      buttons = [
        (0, pad.buttonA), (2, pad.buttonX), (6, pad.buttonMenu),
        (11, pad.dpad.up), (12, pad.dpad.down), (13, pad.dpad.left), (14, pad.dpad.right),
      ]
      stick = nil
    } else {
      return
    }
    let id = nextID
    nextID += 1
    var inputs: [GCControllerButtonInput] = []
    for (button, input) in buttons {
      guard let input else { continue }
      inputs.append(input)
      input.pressedChangedHandler = { [weak self] _, _, down in
        Self.deliverEvent {
          guard let self, self.connections[key]?.id == id else { return }
          self.onButton(id, button, down)
        }
      }
    }
    stick?.xAxis.valueChangedHandler = { [weak self] _, x in
      Self.deliverEvent {
        guard let self, self.connections[key]?.id == id else { return }
        self.onAxis(id, 0, x)
      }
    }
    stick?.yAxis.valueChangedHandler = { [weak self] _, y in
      Self.deliverEvent {
        guard let self, self.connections[key]?.id == id else { return }
        self.onAxis(id, 1, -y)
      }
    }
    connections[key] = Connection(id: id, name: controller.vendorName ?? controller.productCategory,
                                  buttons: inputs, stick: stick)
  }

  private func disconnect(_ key: ObjectIdentifier) {
    guard let connection = connections.removeValue(forKey: key) else { return }
    for input in connection.buttons { input.pressedChangedHandler = nil }
    connection.stick?.xAxis.valueChangedHandler = nil
    connection.stick?.yAxis.valueChangedHandler = nil
    onDisconnect(connection.id)
  }
}
