import Flutter
import Foundation
import UIKit

// The worker serializes the native session, texture updates and input.
final class RuntimePlayback {
  private let queue = DispatchQueue(label: "org.github.krkr2.flutter.runtime", qos: .userInitiated)
  private let channel: FlutterMethodChannel
  private let saveSyncChannel: FlutterMethodChannel
  private weak var registry: FlutterTextureRegistry?
  private let player = aether_runtime_playback_create()
  private var timer: DispatchSourceTimer?
  private var scope: URL?
  private var texture: MediaTexture?
  private var textureID: Int64?
  private var generation: UInt64 = 0
  private var runtime: String?
  private var lastFrame: engine_frame_desc_t?
  private var foreground: Bool
  private var userPaused = false
  private var observers: [NSObjectProtocol] = []
  private var preparingSync: AppleSaveSyncCancellation?
  private var trackingSync: AppleSaveSyncCancellation?
  private var configuringSync: AppleSaveSyncGame?
  private var pendingSyncReads: [FlutterResult] = []
  private var finishingSync = false

  private var canStartStorageWork: Bool {
    timer == nil && preparingSync == nil && configuringSync == nil && !finishingSync
  }

  init(channel: FlutterMethodChannel, saveSyncChannel: FlutterMethodChannel,
       registry: FlutterTextureRegistry) {
    self.channel = channel
    self.saveSyncChannel = saveSyncChannel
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
    onRuntimeThread { aether_runtime_playback_destroy(player) }
    preparingSync?.cancel()
    if preparingSync != nil || trackingSync != nil { _ = AetherCloudSaveSync.shared.begin(.stop) { _ in } }
    scope?.stopAccessingSecurityScopedResource()
    unregisterTexture()
  }

  static func providers() -> [String] {
    (0..<aether_runtime_playback_provider_count()).compactMap {
      aether_runtime_playback_provider_at($0).map { String(cString: $0) }
    }
  }

  func open(resolveLocation: @escaping () throws -> URL?, selectedFile: String?, runtime: String?,
            storage: URL, result: @escaping FlutterResult) {
    queue.async {
      guard self.canStartStorageWork else {
        self.complete(result, self.syncError("save_sync_busy"))
        return
      }
      do {
        guard let location = try resolveLocation() else {
          self.complete(result, self.error("The game location is unavailable. Import it again to renew access."))
          return
        }
        if let game = self.syncGame(location, runtime: runtime), try game.enabled() {
          self.prepareSync(game, location: location, selectedFile: selectedFile, storage: storage, result: result)
          return
        }
        self.complete(result, self.openSession(location, selectedFile: selectedFile, storage: storage))
      } catch CocoaError.fileReadNoSuchFile {
        self.complete(result, self.error("Game folder not found. Import the game again to restore access."))
      } catch {
        self.complete(result, self.error(error.localizedDescription))
      }
    }
  }

  func automaticSaveSync(resolveLocation: @escaping () throws -> URL?, runtime: String?,
                         enabled: Bool?, result: @escaping FlutterResult) {
    queue.async {
      do {
        guard let location = try resolveLocation(), let game = self.syncGame(location, runtime: runtime) else {
          self.complete(result, enabled == nil ? nil : self.syncError("save_sync_unavailable"))
          return
        }
        if let enabled {
          guard self.canStartStorageWork else {
            self.complete(result, self.syncError("save_sync_busy"))
            return
          }
          if enabled, try !game.enabled() {
            self.configuringSync = game
            let started = AetherCloudSaveSync.shared.begin(.enable, path: game.saves.path, game: game.name,
                                                           commitEnable: { try game.setEnabled(true) }) { event in
              self.queue.async {
                self.finishSyncConfiguration()
                self.complete(result, event.status == .ready ? true : self.syncError("save_sync_failed", event.error))
              }
            }
            if !started {
              self.finishSyncConfiguration()
              self.complete(result, self.syncError("save_sync_busy"))
            }
            return
          }
          if !enabled { try game.setEnabled(false) }
          self.complete(result, enabled)
        } else if self.configuringSync?.directory == game.directory {
          self.pendingSyncReads.append(result)
        } else {
          self.complete(result, try game.enabled())
        }
      } catch CocoaError.fileReadNoSuchFile {
        self.complete(result, self.syncError("game_directory_missing"))
      } catch {
        self.complete(result, self.syncError("save_sync_failed", error.localizedDescription))
      }
    }
  }

  private func finishSyncConfiguration() {
    guard let game = configuringSync else { return }
    configuringSync = nil
    let reads = pendingSyncReads
    pendingSyncReads.removeAll()
    guard !reads.isEmpty else { return }
    let status: Any
    do { status = try game.enabled() }
    catch { status = syncError("save_sync_failed", error.localizedDescription) }
    for read in reads { complete(read, status) }
  }

  private func syncGame(_ location: URL, runtime: String?) -> AppleSaveSyncGame? {
    guard AetherCloudSaveSync.containerIdentifier != nil,
          let runtime, Self.providers().contains(runtime) else { return nil }
    return AppleSaveSyncGame(location, inside: AppDelegate.managedLibrary)
  }

  private func prepareSync(_ game: AppleSaveSyncGame, location: URL, selectedFile: String?, storage: URL,
                           result: @escaping FlutterResult) {
    let request = AppleSaveSyncCancellation()
    preparingSync = request
    let started = AetherCloudSaveSync.shared.begin(.start, path: game.saves.path, game: game.name,
                                                   cancellation: request) { [weak self] event in
      guard let self else { return }
      self.queue.async {
        if event.status == .syncError {
          if self.trackingSync === request { self.notifySyncFailure(event) }
          return
        }
        guard self.preparingSync === request else { return }
        self.preparingSync = nil
        do { try request.check() } catch {
          if event.status == .ready { _ = AetherCloudSaveSync.shared.begin(.disable) { _ in } }
          self.complete(result, self.syncError("launch_cancelled"))
          return
        }
        guard event.status == .ready else {
          self.complete(result, self.syncError("save_sync_failed", event.error))
          return
        }
        self.trackingSync = request
        self.complete(result, self.openSession(location, selectedFile: selectedFile, storage: storage))
      }
    }
    if started {
      DispatchQueue.main.async { [channel] in channel.invokeMethod("saveSyncPreparing", arguments: nil) }
    } else {
      preparingSync = nil
      complete(result, syncError("save_sync_busy"))
    }
  }

  private func complete(_ result: @escaping FlutterResult, _ value: Any?) {
    DispatchQueue.main.async { result(value) }
  }

  private func syncError(_ code: String, _ message: String? = nil) -> FlutterError {
    FlutterError(code: code, message: message, details: nil)
  }

  private func notifySyncFailure(_ event: AetherCloudSaveSync.Event) {
    if let message = event.error {
      DispatchQueue.main.async { [saveSyncChannel] in saveSyncChannel.invokeMethod("warning", arguments: message) }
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
      self.preparingSync?.cancel()
      self.closeSession()
      DispatchQueue.main.async { result(nil) }
    }
  }

  func performWhileIdle(_ operation: @escaping () -> Any, busyCode: String,
                        result: @escaping FlutterResult) {
    queue.async {
      let reply = self.canStartStorageWork
        ? operation() : FlutterError(code: busyCode, message: nil, details: nil)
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
      self.onRuntimeThread { aether_runtime_playback_input(self.player, &event) }
    }
  }

  private func setForeground(_ active: Bool) {
    queue.async {
      self.foreground = active
      _ = self.updatePause()
      if !active && self.trackingSync != nil {
        _ = AetherCloudSaveSync.shared.begin(.flush) { [weak self] event in self?.notifySyncFailure(event) }
      }
    }
  }

  private func onRuntimeThread<T>(_ work: () -> T) -> T {
    // EntisGLS pumps SDL3 and EAGL on UIKit's thread. The worker still owns the session.
    if runtime == "entisgls" && !Thread.isMainThread {
      return DispatchQueue.main.sync(execute: work)
    }
    return work()
  }

  private func updatePause() -> Bool {
    guard timer != nil else { return true }
    return onRuntimeThread { aether_runtime_playback_set_paused(player, userPaused || !foreground) }
  }

  private func openSession(_ location: URL, selectedFile: String?, storage: URL) -> Any {
    guard let registry, let player else {
      closeSession()
      return error("Could not create the game session.")
    }
    if location.startAccessingSecurityScopedResource() { scope = location }
    let font = Bundle.main.path(forResource: "aetherkiri-runtime-cjk", ofType: "otf")
    var started = false
    var route: [String: String]?
    var coordinationError: NSError?
    NSFileCoordinator().coordinate(readingItemAt: location, options: [], error: &coordinationError) { readable in
      started = aether_runtime_playback_open_with_library(player, readable.path, selectedFile ?? "",
        storage.path, font ?? "", AppDelegate.managedLibrary.path)
      var info = aether_runtime_launch_info()
      if aether_runtime_playback_launch_info(player, &info),
         let runtime = info.runtime, let host = info.host, let reason = info.reason {
        route = [
          "runtime": String(cString: runtime),
          "host": String(cString: host),
          "reason": String(cString: reason),
        ]
      }
    }
    guard started else {
      let failure = error(coordinationError?.localizedDescription, route: route)
      closeSession()
      return failure
    }
    runtime = route?["runtime"]
    guard onRuntimeThread({ aether_runtime_playback_set_paused(player, !foreground) }) else {
      let failure = error(route: route)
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
    var reply: [String: Any] = ["textureId": id, "session": generation]
    if let route { reply["route"] = route }
    return reply
  }

  private func closeSession() {
    generation &+= 1
    timer?.cancel()
    timer = nil
    onRuntimeThread { aether_runtime_playback_close(player) }
    runtime = nil
    if trackingSync != nil {
      trackingSync = nil
      finishingSync = true
      _ = AetherCloudSaveSync.shared.begin(.stop) { [weak self] event in
        guard let self else { return }
        self.queue.async {
          self.finishingSync = false
          self.notifySyncFailure(event)
        }
      }
    }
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

  private func endSession(_ message: String?) {
    closeSession()
    DispatchQueue.main.async { [channel] in channel.invokeMethod("ended", arguments: message) }
  }

  private func tick() {
    let state = onRuntimeThread { aether_runtime_playback_tick(player) }
    switch state {
    case AETHER_RUNTIME_FAILED, AETHER_RUNTIME_FINISHED:
      endSession(state == AETHER_RUNTIME_FAILED ? error().message : nil)
    case AETHER_RUNTIME_PLAYING:
      if (runtime == "xsystem4" || runtime == "entisgls") && pollRuntimeRequests() {
        endSession(nil)
      } else {
        publishFrame()
      }
    default:
      break
    }
  }

  private func pollRuntimeRequests() -> Bool {
    for _ in 0..<256 {
      var request = aether_runtime_platform_request()
      guard aether_runtime_playback_poll_platform_request(player, &request) else { break }
      guard let operation = request.operation else { continue }
      let name = String(cString: operation)
      if runtime == "entisgls" && name == "runtime_end" { return true }
      guard name == "dialog", let argument = request.argument else { continue }
      let form = String(cString: argument)
      let session = generation
      DispatchQueue.main.async { [weak self] in
        self?.channel.invokeMethod("runtimeDialog", arguments: ["session": session, "argument": form]) { reply in
          guard let self else { return }
          let response = (reply as? Bool) == true ? "result=1&text=" : "result=0&text="
          self.queue.async {
            guard self.generation == session else { return }
            _ = aether_runtime_playback_submit_platform_response(self.player, "dialog", response)
          }
        }
      }
    }
    return false
  }

  private func publishFrame() {
    guard let texture, let id = textureID else { return }
    var frame = engine_frame_desc_t()
    let bytes = onRuntimeThread {
      if var serial = lastFrame?.frame_serial {
        return aether_runtime_playback_read_frame(player, &serial, &frame)
      }
      return aether_runtime_playback_read_frame(player, nil, &frame)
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

  private func error(_ message: String? = nil, route: [String: String]? = nil) -> FlutterError {
    let detail = aether_runtime_playback_error(player).map { String(cString: $0) }
    return FlutterError(code: "runtime_player", message: message ?? detail ?? "Could not play the game.",
                        details: route)
  }
}
