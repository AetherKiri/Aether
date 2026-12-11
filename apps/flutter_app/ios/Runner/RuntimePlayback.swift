import Flutter
import Foundation
import UIKit

// The worker serializes the native session, texture updates and input.
final class RuntimePlayback {
  private let queue = DispatchQueue(label: "org.github.krkr2.flutter.runtime", qos: .userInitiated)
  private let channel: FlutterMethodChannel
  private weak var registry: FlutterTextureRegistry?
  private let player = aether_runtime_playback_create()
  private var timer: DispatchSourceTimer?
  private var scope: URL?
  private var texture: MediaTexture?
  private var textureID: Int64?
  private var lastFrame: engine_frame_desc_t?
  private var foreground: Bool
  private var userPaused = false
  private var observers: [NSObjectProtocol] = []

  init(channel: FlutterMethodChannel, registry: FlutterTextureRegistry) {
    self.channel = channel
    self.registry = registry
    foreground = UIApplication.shared.applicationState == .active
    let notifications = NotificationCenter.default
    observers.append(notifications.addObserver(forName: UIApplication.didBecomeActiveNotification,
                                                object: nil, queue: .main) { [weak self] _ in
      self?.setForeground(true)
    })
    observers.append(notifications.addObserver(forName: UIApplication.willResignActiveNotification,
                                                object: nil, queue: .main) { [weak self] _ in
      self?.setForeground(false)
    })
  }

  deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    timer?.cancel()
    aether_runtime_playback_destroy(player)
    scope?.stopAccessingSecurityScopedResource()
    unregisterTexture()
  }

  static func providers() -> [String] {
    (0..<aether_runtime_playback_provider_count()).compactMap {
      aether_runtime_playback_provider_at($0).map { String(cString: $0) }
    }
  }

  func open(resolveLocation: @escaping () throws -> URL?, selectedFile: String?,
            storage: URL, result: @escaping FlutterResult) {
    queue.async {
      let reply: Any
      do {
        if let location = try resolveLocation() {
          reply = self.openSession(location, selectedFile: selectedFile, storage: storage)
        } else {
          reply = self.error("The game location is unavailable. Import it again to renew access.")
        }
      } catch {
        reply = self.error(error.localizedDescription)
      }
      DispatchQueue.main.async { result(reply) }
    }
  }

  func setPaused(_ paused: Bool, result: @escaping FlutterResult) {
    queue.async {
      self.userPaused = paused
      let updated = self.updatePause()
      let reply = updated ? nil : self.error()
      DispatchQueue.main.async { result(reply) }
    }
  }

  func close(_ result: @escaping FlutterResult) {
    queue.async {
      self.closeSession()
      DispatchQueue.main.async { result(nil) }
    }
  }

  func exchangeSaves(_ operation: @escaping () -> Any, result: @escaping FlutterResult) {
    queue.async {
      let reply = self.timer == nil
        ? operation() : FlutterError(code: "save_busy", message: nil, details: nil)
      DispatchQueue.main.async { result(reply) }
    }
  }

  func input(_ values: [String: NSNumber]) {
    queue.async {
      var event = engine_input_event_t()
      event.struct_size = UInt32(MemoryLayout<engine_input_event_t>.size)
      event.type = values["type"]?.uint32Value ?? 0
      event.key_code = values["key"]?.int32Value ?? 0
      event.unicode_codepoint = values["unicode"]?.uint32Value ?? 0
      event.x = values["x"]?.doubleValue ?? 0
      event.y = values["y"]?.doubleValue ?? 0
      event.delta_y = values["scroll"]?.doubleValue ?? 0
      event.button = values["button"]?.int32Value ?? 0
      event.pointer_id = values["pointer"]?.int32Value ?? 0
      if values["cancelled"]?.boolValue == true {
        event.modifiers = Int32(ENGINE_INPUT_MODIFIER_POINTER_CANCEL.rawValue)
      }
      aether_runtime_playback_input(self.player, &event)
    }
  }

  private func setForeground(_ active: Bool) {
    queue.async {
      self.foreground = active
      _ = self.updatePause()
    }
  }

  private func updatePause() -> Bool {
    guard timer != nil else { return true }
    return aether_runtime_playback_set_paused(player, userPaused || !foreground)
  }

  private func openSession(_ location: URL, selectedFile: String?, storage: URL) -> Any {
    closeSession()
    guard let registry, let player else { return error("Could not create the game session.") }
    if location.startAccessingSecurityScopedResource() { scope = location }
    let font = Bundle.main.path(forResource: "aetherkiri-runtime-cjk", ofType: "otf")
    var started = false
    var coordinationError: NSError?
    NSFileCoordinator().coordinate(readingItemAt: location, options: [], error: &coordinationError) { readable in
      started = aether_runtime_playback_open(player, readable.path, selectedFile ?? "", storage.path, font ?? "")
    }
    guard started else {
      let failure = error(coordinationError?.localizedDescription)
      closeSession()
      return failure
    }
    guard aether_runtime_playback_set_paused(player, !foreground) else {
      let failure = error()
      closeSession()
      return failure
    }
    let texture = MediaTexture()
    self.texture = texture
    let id = DispatchQueue.main.sync { registry.register(texture) }
    textureID = id
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16), leeway: .milliseconds(2))
    timer.setEventHandler { [weak self] in self?.tick() }
    self.timer = timer
    timer.activate()
    return ["textureId": id]
  }

  private func closeSession() {
    timer?.cancel()
    timer = nil
    aether_runtime_playback_close(player)
    scope?.stopAccessingSecurityScopedResource()
    scope = nil
    unregisterTexture()
    textureID = nil
    texture = nil
    lastFrame = nil
    userPaused = false
  }

  private func unregisterTexture() {
    if let id = textureID {
      DispatchQueue.main.async { [weak registry] in registry?.unregisterTexture(id) }
    }
  }

  private func tick() {
    switch aether_runtime_playback_tick(player) {
    case AETHER_RUNTIME_FAILED:
      let message = error().message
      closeSession()
      DispatchQueue.main.async { [channel] in channel.invokeMethod("ended", arguments: message) }
    case AETHER_RUNTIME_PLAYING:
      publishFrame()
    default:
      break
    }
  }

  private func publishFrame() {
    guard let texture, let id = textureID else { return }
    var frame = engine_frame_desc_t()
    let bytes: UnsafePointer<UInt8>?
    if var serial = lastFrame?.frame_serial {
      bytes = aether_runtime_playback_read_frame(player, &serial, &frame)
    } else {
      bytes = aether_runtime_playback_read_frame(player, nil, &frame)
    }
    guard let bytes,
          texture.update(bytes, width: frame.width, height: frame.height, stride: frame.stride_bytes) else { return }
    let resized = lastFrame?.width != frame.width || lastFrame?.height != frame.height
    lastFrame = frame
    let size = ["width": frame.width, "height": frame.height]
    DispatchQueue.main.async { [weak registry, channel] in
      registry?.textureFrameAvailable(id)
      if resized { channel.invokeMethod("frameSize", arguments: size) }
    }
  }

  private func error(_ message: String? = nil) -> FlutterError {
    let detail = aether_runtime_playback_error(player).map { String(cString: $0) }
    return FlutterError(code: "runtime_player", message: message ?? detail ?? "Could not play the game.",
                        details: nil)
  }
}
