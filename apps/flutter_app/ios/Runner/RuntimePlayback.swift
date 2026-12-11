import CoreVideo
import Flutter
import Foundation
import UIKit

// KiriKiri needs a stable OS thread, and SoftPal needs a larger stack.
private final class RuntimeOwnerThread {
  private final class Mailbox {
    let condition = NSCondition()
    var pending: (() -> Void)?
    var stopped = false

    func run() {
      while true {
        condition.lock()
        while pending == nil && !stopped { condition.wait() }
        let work = pending
        pending = nil
        condition.unlock()
        guard let work else { return }
        autoreleasepool(invoking: work)
      }
    }
  }

  private let mailbox = Mailbox()
  private let thread: Thread

  init(stackSize: Int) {
    let mailbox = self.mailbox
    thread = Thread { mailbox.run() }
    thread.name = "Aether iOS runtime"
    thread.qualityOfService = .userInitiated
    thread.stackSize = stackSize
    thread.start()
  }

  deinit {
    mailbox.condition.lock()
    mailbox.stopped = true
    mailbox.condition.signal()
    mailbox.condition.unlock()
  }

  // RuntimePlayback serializes callers.
  func sync<T>(_ work: @escaping () -> T) -> T {
    let finished = DispatchSemaphore(value: 0)
    var result: T?
    mailbox.condition.lock()
    mailbox.pending = {
      result = work()
      finished.signal()
    }
    mailbox.condition.signal()
    mailbox.condition.unlock()
    finished.wait()
    return result!
  }
}

// The queue coordinates storage, input and frame publication.
final class RuntimePlayback {
  var chooseRuntimeFile: (([String: String], @escaping (URL?, URL?) -> Void) -> Void)?
  var cancelRuntimeFile: (() -> Void)?

  private let queue = DispatchQueue(label: "org.github.krkr2.flutter.runtime", qos: .userInitiated)
  private let channel: FlutterMethodChannel
  private let saveSyncChannel: FlutterMethodChannel
  private let runtimeOwner: RuntimeOwnerThread?
  private weak var registry: FlutterTextureRegistry?
  private let player = aether_runtime_playback_create()
  private var timer: DispatchSourceTimer?
  private var scope: URL?
  private var texture: MediaTexture?
  private var textureID: Int64?
  private var generation: UInt64 = 0
  private var runtime: String?
  private var platformIsReady = false
  private var softPalHttpTask: Task<Void, Never>?
  private var runtimeFilePending = false
  private var runtimeFileScopes: [URL] = []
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
    let providers = Self.providers()
    if providers.contains("softpal") {
      runtimeOwner = RuntimeOwnerThread(stackSize: 8 * 1024 * 1024)
    } else {
      runtimeOwner = providers.contains("kirikiri") || providers.contains("yuris")
        ? RuntimeOwnerThread(stackSize: 2 * 1024 * 1024) : nil
    }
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
    softPalHttpTask?.cancel()
    let player = self.player
    onRuntimeThread { aether_runtime_playback_destroy(player) }
    preparingSync?.cancel()
    if preparingSync != nil || trackingSync != nil { _ = AetherCloudSaveSync.shared.begin(.stop) { _ in } }
    scope?.stopAccessingSecurityScopedResource()
    for file in runtimeFileScopes { file.stopAccessingSecurityScopedResource() }
    unregisterTexture()
  }

  static func providers() -> [String] {
    (0..<aether_runtime_playback_provider_count()).compactMap {
      aether_runtime_playback_provider_at($0).map { String(cString: $0) }
    }
  }

  func open(resolveLocation: @escaping () throws -> URL?, selectedFile: String?, runtime: String?,
            priorGamePath: String?, storage: URL, result: @escaping FlutterResult) {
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
          self.prepareSync(game, location: location, selectedFile: selectedFile, runtime: runtime,
                           priorGamePath: priorGamePath, storage: storage, result: result)
          return
        }
        self.complete(result, self.openSession(location, selectedFile: selectedFile, previousRuntime: runtime,
                                              priorGamePath: priorGamePath, storage: storage))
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

  private func prepareSync(_ game: AppleSaveSyncGame, location: URL, selectedFile: String?, runtime: String?,
                           priorGamePath: String?, storage: URL, result: @escaping FlutterResult) {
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
        self.complete(result, self.openSession(location, selectedFile: selectedFile, previousRuntime: runtime,
                                              priorGamePath: priorGamePath, storage: storage))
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
      event.modifiers = values["modifiers"]?.int32Value ?? 0
      if values["cancelled"]?.boolValue == true {
        event.modifiers |= Int32(ENGINE_INPUT_MODIFIER_POINTER_CANCEL.rawValue)
      }
      self.onRuntimeThread { aether_runtime_playback_input(self.player, &event) }
    }
  }

  private var needsPlatformReady: Bool {
    runtime == "softpal" || runtime == "kaguya" || runtime == "systemc" || runtime == "escude" ||
      runtime == "yuris" || runtime == "catsystem2"
  }

  func platformReady(_ session: UInt64?) {
    queue.async {
      if self.needsPlatformReady, session == self.generation { self.platformIsReady = true }
    }
  }

  func softPalNameChanged(_ session: UInt64, value: String) {
    queue.async {
      guard self.runtime == "softpal", self.platformIsReady, self.generation == session else { return }
      self.submitRuntimeResponse("softpal_name_editor", value)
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

  private func onRuntimeThread<T>(_ work: @escaping () -> T) -> T {
    // EntisGLS pumps SDL3 and EAGL on UIKit's thread. The worker still owns the session.
    if runtime == "entisgls" {
      return Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
    }
    if let runtimeOwner { return runtimeOwner.sync(work) }
    return work()
  }

  private func updatePause() -> Bool {
    guard timer != nil else { return true }
    return onRuntimeThread { aether_runtime_playback_set_paused(self.player, self.userPaused || !self.foreground) }
  }

  private func openSession(_ location: URL, selectedFile: String?, previousRuntime: String?,
                           priorGamePath: String?, storage: URL) -> Any {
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
      started = onRuntimeThread {
        aether_runtime_playback_open_ios_game(player, readable.path, selectedFile ?? "",
          storage.path, font ?? "", AppDelegate.managedLibrary.path, previousRuntime ?? "", priorGamePath ?? "")
      }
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
    self.runtime = route?["runtime"]
    guard onRuntimeThread({ aether_runtime_playback_set_paused(player, !self.foreground) }) else {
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
    if needsPlatformReady { reply["requiresPlatformReady"] = true }
    if let route { reply["route"] = route }
    return reply
  }

  private func closeSession() {
    generation &+= 1
    platformIsReady = false
    softPalHttpTask?.cancel()
    softPalHttpTask = nil
    if runtimeFilePending {
      runtimeFilePending = false
      DispatchQueue.main.async { [cancelRuntimeFile] in cancelRuntimeFile?() }
    }
    timer?.cancel()
    timer = nil
    onRuntimeThread { aether_runtime_playback_close(self.player) }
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
    for file in runtimeFileScopes { file.stopAccessingSecurityScopedResource() }
    runtimeFileScopes.removeAll()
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
    let state = onRuntimeThread { aether_runtime_playback_tick(self.player) }
    switch state {
    case AETHER_RUNTIME_FAILED, AETHER_RUNTIME_FINISHED:
      endSession(state == AETHER_RUNTIME_FAILED ? error().message : nil)
    case AETHER_RUNTIME_PLAYING:
      switch runtime {
      case "xsystem4", "entisgls", "minori", "exhibit", "majiro", "siglus", "softpal", "kaguya", "systemc", "escude", "yuris", "catsystem2":
        if needsPlatformReady, !platformIsReady { break }
        if pollRuntimeRequests() {
          endSession(nil)
          return
        }
      default:
        break
      }
      publishFrame()
    default:
      break
    }
  }

  private func pollRuntimeRequests() -> Bool {
    for _ in 0..<256 {
      var request = aether_runtime_platform_request()
      guard onRuntimeThread({ aether_runtime_playback_poll_platform_request(self.player, &request) }) else { break }
      guard let operation = request.operation else { continue }
      let name = String(cString: operation)
      if name == "escude.end", runtime == "escude" { return true }
      if name == "yuris.end", runtime == "yuris" { return true }
      if name == "runtime_end",
         ["entisgls", "exhibit", "majiro", "softpal", "kaguya", "systemc"].contains(runtime ?? "") {
        return true
      }
      guard let argument = request.argument else { continue }
      let form = String(cString: argument)
      if runtime == "siglus" {
        handleSiglusRequest(name, form: form)
        continue
      }
      if runtime == "softpal" {
        handleSoftPalRequest(name, form: form)
        continue
      }
      switch name {
      case "runtime_popup_menu" where runtime == "kaguya":
        guard let entries = (try? JSONSerialization.jsonObject(with: Data(form.utf8))) as? [[String: Any]],
              !entries.isEmpty else {
          submitRuntimeResponse(name, "")
          continue
        }
        requestRuntimePrompt("runtimePopupMenu", operation: name, arguments: ["entries": entries]) {
          ($0 as? String) ?? ""
        }
      case "runtime_aspect_mode" where runtime == "systemc":
        sendRuntimeEvent("runtimeAspectMode", arguments: ["mode": form])
      case "escude.dialog" where runtime == "escude":
        requestEscudeDialog(form, operation: name)
      case "yuris.dialog" where runtime == "yuris":
        requestYurisDialog(form, operation: name)
      case "yuris.toolbar" where runtime == "yuris":
        submitRuntimeResponse(name, form)
      case "clipboard.set" where runtime == "yuris":
        DispatchQueue.main.async { UIPasteboard.general.string = form }
      case "dialog" where runtime == "catsystem2":
        requestRuntimePrompt("runtimePlatformDialog", operation: name, arguments: ["argument": form]) {
          ($0 as? String) ?? "result=0&text="
        }
      case "dialog":
        requestRuntimePrompt("runtimeDialog", operation: name, arguments: ["argument": form]) {
          ($0 as? Bool) == true ? "result=1&text=" : "result=0&text="
        }
      case "runtime_form" where runtime == "exhibit" || runtime == "catsystem2":
        requestRuntimePrompt("runtimeForm", operation: name, arguments: ["argument": form]) {
          ($0 as? String) ?? #"{"result":"2","values":{}}"#
        }
      case "exhibit_shortcut_file" where runtime == "exhibit":
        guard form == "import" || form == "export" else {
          submitRuntimeResponse(name, "")
          continue
        }
        requestRuntimeFile([
          "save": form == "export" ? "1" : "0",
          "initial": "shortcuts.rnf",
          "extension": "rnf",
        ], operation: name) { $0 ?? "" }
      case "runtime_open_url" where runtime == "exhibit", "escude.shell" where runtime == "escude",
           "open_browser" where runtime == "yuris":
        if let url = URL(string: form),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
           let host = url.host, !host.isEmpty {
          DispatchQueue.main.async { UIApplication.shared.open(url) }
        }
      case "majiro_message" where runtime == "majiro":
        guard let message = (try? JSONSerialization.jsonObject(with: Data(form.utf8))) as? [String: Any] else {
          submitRuntimeResponse(name, "0")
          continue
        }
        requestRuntimePrompt("runtimeMessage", operation: name, arguments: [
          "title": message["title"] as? String ?? "",
          "message": message["message"] as? String ?? "",
          "buttons": (message["style"] as? Int ?? 0) & 15
        ]) { reply in
          (reply as? Bool) == true ? "1" : "0"
        }
      case "text_input" where runtime == "minori" || runtime == "yuris":
        let fields = form.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3 else {
          submitRuntimeResponse(name, "result=cancel")
          continue
        }
        let prompt = ["title": String(fields[0]), "prompt": String(fields[1]), "initial": String(fields[2])]
        requestRuntimePrompt("textInput", operation: name, arguments: prompt) { reply in
          guard let text = reply as? String else { return "result=cancel" }
          return "result=ok\t" + text
        }
      case "minori_select":
        guard let choices = (try? JSONSerialization.jsonObject(with: Data(form.utf8))) as? [String: Any] else {
          submitRuntimeResponse(name, "index=-1")
          continue
        }
        requestRuntimePrompt("choices", operation: name, arguments: choices) { reply in
          "index=\(reply as? Int ?? -1)"
        }
      case "runtime_overlay":
        guard var overlay = (try? JSONSerialization.jsonObject(with: Data(form.utf8))) as? [String: Any] else {
          continue
        }
        overlay["session"] = generation
        DispatchQueue.main.async { [channel, overlay] in channel.invokeMethod("runtimeOverlay", arguments: overlay) }
      default:
        break
      }
    }
    return false
  }

  private func requestEscudeDialog(_ argument: String, operation: String) {
    let fields = argument.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
    guard fields.count == 3, let flags = UInt32(fields[0]) else {
      submitRuntimeResponse(operation, "2")
      return
    }
    let buttons: String
    let dismissed: String
    switch flags & 15 {
    case 0: (buttons, dismissed) = ("1:OK", "1")
    case 2: (buttons, dismissed) = ("3:Abort|4:Retry|5:Ignore", "2")
    case 3: (buttons, dismissed) = ("6:Yes|7:No|2:Cancel", "2")
    case 4: (buttons, dismissed) = ("6:Yes|7:No", "7")
    case 5: (buttons, dismissed) = ("4:Retry|2:Cancel", "2")
    default: (buttons, dismissed) = ("1:OK|2:Cancel", "2")
    }
    requestPlatformDialog(operation, title: String(fields[1]), message: String(fields[2]), buttons: buttons) { answer in
      let ids = buttons.split(separator: "|").map { $0.prefix(while: { $0 != ":" }) }
      if let answer, ids.contains(Substring(answer)) { return answer }
      return dismissed
    }
  }

  private func requestYurisDialog(_ argument: String, operation: String) {
    // The message can contain tabs. Its boundaries are the title at the front
    // and the default text and mode at the end of the provider payload.
    guard let titleEnd = argument.firstIndex(of: "\t"),
          let modeStart = argument.lastIndex(of: "\t"), titleEnd < modeStart,
          let defaultStart = argument[..<modeStart].lastIndex(of: "\t"), titleEnd < defaultStart else {
      submitRuntimeResponse(operation, "0")
      return
    }
    let mode = argument[argument.index(after: modeStart)...].lowercased()
    let buttons: String
    switch mode {
    case "ok": buttons = "1:OK"
    case "okcancel": buttons = "1:OK|3:Cancel"
    case "yesno": buttons = "1:Yes|2:No"
    case "yesnocancel": buttons = "1:Yes|2:No|3:Cancel"
    default:
      submitRuntimeResponse(operation, "0")
      return
    }
    let title = String(argument[..<titleEnd])
    let message = String(argument[argument.index(after: titleEnd)..<defaultStart])
    requestPlatformDialog(operation, title: title, message: message, buttons: buttons) { answer in
      if answer == "1" { return "1" }
      if answer == "2", mode == "yesno" || mode == "yesnocancel" { return "2" }
      return "0"
    }
  }

  private func requestPlatformDialog(_ operation: String, title: String, message: String, buttons: String,
                                     response: @escaping (String?) -> String) {
    var form = URLComponents()
    form.queryItems = [
      URLQueryItem(name: "title", value: title),
      URLQueryItem(name: "message", value: message),
      URLQueryItem(name: "buttons", value: buttons),
    ]
    let query = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B") ?? ""
    requestRuntimePrompt("runtimePlatformDialog", operation: operation, arguments: ["argument": query]) { reply in
      let items = (reply as? String).flatMap { URLComponents(string: "?" + $0)?.queryItems }
      return response(items?.first { $0.name == "result" }?.value)
    }
  }

  private func handleSiglusRequest(_ operation: String, form: String) {
    let fields = URLComponents(string: "?" + form)?.queryItems ?? []
    switch operation {
    case "siglus_cursor_visible":
      let visible = fields.first { $0.name == "visible" }?.value != "0"
      let session = generation
      DispatchQueue.main.async { [channel] in
        channel.invokeMethod("cursorVisibility", arguments: ["session": session, "visible": visible])
      }
    case "siglus_capture_file", "siglus_tweet", "siglus_joypad_config":
      // Complete the VM's modal wait with its cancel response.
      if let value = fields.first(where: { $0.name == "id" })?.value, let id = UInt64(value) {
        submitRuntimeResponse(operation, "id=\(id)")
      }
    default:
      break
    }
  }

  private func handleSoftPalRequest(_ operation: String, form: String) {
    let fields = (URLComponents(string: "?" + form)?.queryItems ?? []).reduce(into: [String: String]()) {
      $0[$1.name] = $1.value
    }
    switch operation {
    case "dialog":
      requestRuntimePrompt("runtimePlatformDialog", operation: operation, arguments: ["argument": form]) {
        ($0 as? String) ?? "result=0&text="
      }
    case "softpal_name_editor":
      sendRuntimeEvent("softPalNameEditor", arguments: ["fields": fields])
    case "softpal_stand_dialog":
      requestRuntimePrompt("softPalStandDialog", operation: operation, arguments: ["fields": fields]) {
        ($0 as? String) ?? "accepted=0"
      }
    case "softpal_aspect_mode":
      let modes = ["stretch", "contain", "native", "cover"]
      if let mode = Int(form) {
        sendRuntimeEvent("runtimeAspectMode", arguments: ["mode": modes[max(0, min(3, mode))]])
      }
    case "softpal_cursor_visible":
      sendRuntimeEvent("cursorVisibility", arguments: ["visible": fields["visible"] != "0"])
    case "softpal_window_geometry":
      requestSoftPalGeometry(operation)
    case "softpal_http_get":
      requestSoftPalHttp(fields["url"], operation: operation)
    case "softpal_file_dialog":
      requestRuntimeFile(fields, operation: operation) { path in
        guard let path = path?.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
          return "accepted=0&path="
        }
        return "accepted=1&path=" + path
      }
    case "softpal_open_target":
      if let target = fields["target"], !target.isEmpty {
        let url = target.hasPrefix("/") ? URL(fileURLWithPath: target) : URL(string: target)
        if let url, ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") {
          DispatchQueue.main.async { UIApplication.shared.open(url) }
        }
      }
    default:
      break
    }
  }

  private func requestRuntimeFile(_ fields: [String: String], operation: String,
                                  response: @escaping (String?) -> String) {
    guard !runtimeFilePending, let chooseRuntimeFile else {
      submitRuntimeResponse(operation, response(nil))
      return
    }
    runtimeFilePending = true
    let session = generation
    DispatchQueue.main.async { [weak self] in
      chooseRuntimeFile(fields) { resource, destination in
        guard let self else { return }
        self.queue.async {
          guard self.generation == session else { return }
          self.runtimeFilePending = false
          guard let resource, let destination else {
            self.submitRuntimeResponse(operation, response(nil))
            return
          }
          if resource.startAccessingSecurityScopedResource() { self.runtimeFileScopes.append(resource) }
          self.submitRuntimeResponse(operation, response(destination.path))
        }
      }
    }
  }

  private func requestSoftPalGeometry(_ operation: String) {
    let session = generation
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }?.keyWindow
      let screen = window?.windowScene?.screen
      let size = screen?.nativeBounds.size ?? .zero
      let origin = window?.frame.origin ?? .zero
      let scale = screen?.nativeScale ?? 1
      let reply = "monitor_width=\(Int(size.width))&monitor_height=\(Int(size.height))" +
        "&window_x=\(Int(origin.x * scale))&window_y=\(Int(origin.y * scale))&monitor_x=0&monitor_y=0"
      self.queue.async {
        guard self.generation == session else { return }
        self.submitRuntimeResponse(operation, reply)
      }
    }
  }

  private func requestSoftPalHttp(_ value: String?, operation: String) {
    guard let value, let url = URL(string: value), let scheme = url.scheme?.lowercased(),
          ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else {
      submitRuntimeResponse(operation, "ok=0")
      return
    }
    let session = generation
    softPalHttpTask?.cancel()
    softPalHttpTask = Task { [weak self] in
      let reply = await Self.fetchSoftPalResponse(url)
      guard !Task.isCancelled, let self else { return }
      self.queue.async {
        guard self.generation == session else { return }
        self.softPalHttpTask = nil
        self.submitRuntimeResponse(operation, reply)
      }
    }
  }

  private static func fetchSoftPalResponse(_ url: URL) async -> String {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 15
    configuration.httpShouldSetCookies = false
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    do {
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode),
            response.expectedContentLength <= 2046 else { return "ok=0" }
      var body = Data()
      for try await byte in bytes {
        guard body.count < 2046 else { return "ok=0" }
        body.append(byte)
      }
      let encoded = body.base64EncodedString().addingPercentEncoding(withAllowedCharacters: .alphanumerics)
      return encoded.map { "ok=1&body=" + $0 } ?? "ok=0"
    } catch {
      return "ok=0"
    }
  }

  private func sendRuntimeEvent(_ method: String, arguments: [String: Any]) {
    var payload = arguments
    payload["session"] = generation
    DispatchQueue.main.async { [channel, payload] in channel.invokeMethod(method, arguments: payload) }
  }

  private func requestRuntimePrompt(_ method: String, operation: String, arguments: [String: Any],
                                    response: @escaping (Any?) -> String) {
    let session = generation
    var payload = arguments
    payload["session"] = session
    DispatchQueue.main.async { [weak self, payload] in
      self?.channel.invokeMethod(method, arguments: payload) { [weak self] reply in
        guard let self else { return }
        let answer = response(reply)
        self.queue.async {
          guard self.generation == session else { return }
          self.submitRuntimeResponse(operation, answer)
        }
      }
    }
  }

  private func submitRuntimeResponse(_ operation: String, _ response: String) {
    _ = onRuntimeThread {
      aether_runtime_playback_submit_platform_response(self.player, operation, response)
    }
  }

  private func publishFrame() {
    guard let texture, let id = textureID else { return }
    var frame = engine_frame_desc_t()
    var metalFrame: CVPixelBuffer?
    let bytes = onRuntimeThread { () -> UnsafePointer<UInt8>? in
      func read(_ serial: UnsafePointer<UInt64>?) -> UnsafePointer<UInt8>? {
        if self.runtime == "kirikiri" {
          metalFrame = aether_runtime_playback_copy_metal_frame(self.player, serial, &frame)
          if metalFrame != nil { return nil }
        }
        return aether_runtime_playback_read_frame(self.player, serial, &frame)
      }
      if var serial = self.lastFrame?.frame_serial {
        return read(&serial)
      }
      return read(nil)
    }
    if let metalFrame {
      texture.publish(metalFrame)
    } else {
      guard let bytes,
            texture.update(bytes, width: frame.width, height: frame.height, stride: frame.stride_bytes)
      else { return }
    }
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
