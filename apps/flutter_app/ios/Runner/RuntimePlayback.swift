import CoreVideo
import Flutter
import Foundation
import QuickLook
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
  struct RenderPreferences {
    let scalingOverride: String?
    let defaultScaling: String?
    let resolutionOverride: String?
    let defaultResolution: String?
    let frameEnhancement: String?
    let appFrameEnhancement: String?
  }

  private static let exhibitAspectModes: Set<String> = ["contain", "native", "cover", "stretch"]

  var chooseRuntimeFile: (([String: String], @escaping (URL?, URL?) -> Void) -> Void)?
  var cancelRuntimeFile: (() -> Void)?
  var runtimePresenter: (() -> UIViewController?)?

  private let queue = DispatchQueue(label: "org.github.krkr2.flutter.runtime", qos: .userInitiated)
  private let channel: FlutterMethodChannel
  private let saveSyncChannel: FlutterMethodChannel
  private let runtimeOwner: RuntimeOwnerThread?
  private weak var registry: FlutterTextureRegistry?
  private let player = aether_runtime_playback_create()
  private var timer: DispatchSourceTimer?
  private var texture: MediaTexture?
  private var textureID: Int64?
  // UIKit checks the generation without waiting on the runtime queue.
  private let generationLock = NSLock()
  private var generation: UInt64 = 0
  private var runtime: String?
  private var pendingArtemisSelection = false
  private var platformIsReady = false
  private var lastGameTextInput: [String: Any]?
  private var softPalHttpTask: Task<Void, Never>?
  private var runtimeFilePending = false
  private var runtimeFileScopes: [URL] = []
  private struct SiglusRequest: Equatable {
    let session: UInt64
    let id: UInt64
    let operation: String
  }
  private struct SiglusPointer: Hashable {
    let id: Int32
    let button: Int32
  }
  private var siglusRequest: SiglusRequest?
  private var siglusSharePNG: Data?
  private var siglusKeys: SiglusKeyState?
  private var siglusPointers: Set<SiglusPointer> = []
  private var siglusControllerBlocked = false
  // The presentation and Apple controller callbacks belong to the main queue.
  private var siglusControllers: SiglusControllerMonitor?
  private lazy var siglusPresentation = SiglusPresentation { [weak self] in self?.runtimePresenter?() }
  private var qlieFontLocations: (game: URL, fonts: URL)?
  private var majiroGameRoot: URL?
  private var majiroManualPending = false
  // Only UIKit's main queue accesses the preview.
  private var majiroManualPreview: MajiroManualPreview?
  private var majiroFormActive = false
  private var majiroFormPreview: (slot: Int, requestID: Int)?
  private var lastFrame: engine_frame_desc_t?
  private var lastFrameWasSiglusMetal = false
  private var lastOutputSize: aether_frame_output_size?
  private var outputViewport = aether_frame_output_size()
  private var outputRenderer: OpaquePointer?
  private var frameEnhancementRequested = false
  private var lastFrameEnhancementActive: Bool?
  private var exhibitAspectKey: String?
  private var refreshFrame = false
  private var foreground: Bool
  private var userPaused = false
  private var observers: [NSObjectProtocol] = []
  // One owner covers a native session or a dedicated view, even when its game
  // has sync disabled. All state transitions run on the runtime queue.
  private final class SaveSyncSession {
    enum Stage { case reserved, untracked, preparing, tracking, cancelling, finishing }

    let dedicated: UUID?
    let cancellation = AppleSaveSyncCancellation()
    var stage = Stage.reserved
    var grant: AppleGameGrant?
    var preparation: ((String?, String?) -> Void)?
    var validateRoute: (() -> Bool)?

    init(dedicated: UUID? = nil, grant: AppleGameGrant? = nil) {
      self.dedicated = dedicated
      self.grant = grant
    }
  }

  final class DedicatedSaveSession {
    fileprivate let id = UUID()
    fileprivate var closed = false
    private let playback: RuntimePlayback

    fileprivate init(playback: RuntimePlayback) { self.playback = playback }

    func reserve(_ completion: @escaping (String?) -> Void) {
      playback.reserveDedicated(self, completion: completion)
    }

    func prepare(runtime: String, grant: AppleGameGrant, savedata: URL,
                 allowAutomaticSync: Bool = true, onSyncing: (() -> Void)? = nil,
                 completion: @escaping (String?) -> Void) {
      playback.prepareDedicated(self, runtime: runtime, grant: grant, savedata: savedata,
                                allowAutomaticSync: allowAutomaticSync, onSyncing: onSyncing,
                                completion: completion)
    }

    func close() { playback.closeDedicated(self) }
  }

  private var saveSyncSession: SaveSyncSession?
  private var configuringSync: AppleSaveSyncGame?
  private var pendingSyncReads: [FlutterResult] = []

  private var canStartStorageWork: Bool {
    timer == nil && saveSyncSession == nil && configuringSync == nil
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
    aether_frame_output_apple_renderer_destroy(outputRenderer)
    if let session = saveSyncSession {
      switch session.stage {
      case .preparing, .cancelling:
        session.cancellation.cancel()
        _ = AetherCloudSaveSync.shared.begin(.disable) { _ in withExtendedLifetime(session) {} }
      case .tracking:
        _ = AetherCloudSaveSync.shared.begin(.stop) { _ in withExtendedLifetime(session) {} }
      case .reserved, .untracked, .finishing:
        break
      }
    }
    for file in runtimeFileScopes { file.stopAccessingSecurityScopedResource() }
    unregisterTexture()
  }

  static func providers() -> [String] {
    (0..<aether_runtime_playback_provider_count()).compactMap {
      aether_runtime_playback_provider_at($0).map { String(cString: $0) }
    }
  }

  func open(resolveLocation: @escaping () throws -> AppDelegate.GameLocation?, selectedFile: String?, runtime: String?,
            startupScript: String?, priorGamePath: String?, storage: URL, pluginLoadMode: String?, rendering: RenderPreferences,
            result: @escaping FlutterResult) {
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
        let grant = AppleGameGrant(location.scopeURL)
        let game = self.syncGame(location, runtime: runtime, selectedFile: selectedFile)
        let enabled = try game?.enabled() == true
        if let game, enabled, !self.prepareSaveSyncBank(game, storage: storage) {
          self.complete(result, self.syncError("save_sync_failed"))
          return
        }
        let session = SaveSyncSession(grant: grant)
        self.saveSyncSession = session
        let open = { [weak self] in
          guard let self else { return }
          self.complete(result, self.openSession(location, selectedFile: selectedFile, previousRuntime: runtime,
                                                startupScript: startupScript, priorGamePath: priorGamePath, storage: storage,
                                                pluginLoadMode: pluginLoadMode, rendering: rendering))
        }
        if let game, enabled {
          self.startSaveSync(session, game: game, onSyncing: { [channel = self.channel] in
            channel.invokeMethod("saveSyncPreparing", arguments: nil)
          }) { [weak self] code, message in
            guard let self else { return }
            if let code { self.complete(result, self.syncError(code, message)) }
            else { open() }
          }
        } else {
          session.stage = .untracked
          open()
        }
      } catch CocoaError.fileReadNoSuchFile {
        self.complete(result, self.error("Game folder not found. Import the game again to restore access."))
      } catch {
        self.complete(result, self.error(error.localizedDescription))
      }
    }
  }

  func automaticSaveSync(resolveLocation: @escaping () throws -> AppDelegate.GameLocation?, runtime: String?,
                         selectedFile: String?, storage: URL, enabled: Bool?, result: @escaping FlutterResult) {
    queue.async {
      do {
        guard let location = try resolveLocation(),
              let game = self.syncGame(location, runtime: runtime, selectedFile: selectedFile, includeDedicated: true) else {
          self.complete(result, enabled == nil ? nil : self.syncError("save_sync_unavailable"))
          return
        }
        if let enabled {
          guard self.canStartStorageWork else {
            self.complete(result, self.syncError("save_sync_busy"))
            return
          }
          let grant = AppleGameGrant(location.scopeURL)
          defer { withExtendedLifetime(grant) {} }
          if enabled, try !game.enabled(validateBankPreferences: true) {
            guard self.prepareSaveSyncBank(game, storage: storage) else {
              self.complete(result, self.syncError("save_sync_failed"))
              return
            }
            self.configuringSync = game
            let started = AetherCloudSaveSync.shared.begin(.enable, path: game.saves.path, game: game.name,
                                                           bank: game.bank,
                                                           commitEnable: { try game.setEnabled(true) }) { event in
              self.queue.async {
                withExtendedLifetime(grant) {
                  self.finishSyncConfiguration()
                  self.complete(result, event.status == .ready ? true : self.syncError("save_sync_failed", event.error))
                }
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
        } else if self.configuringSync == game {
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

  private func prepareSaveSyncBank(_ game: AppleSaveSyncGame, storage: URL) -> Bool {
    guard game.saves.lastPathComponent == "SaveData" else { return true }
    var prepared = false
    NSFileCoordinator().coordinate(writingItemAt: game.directory, options: [], error: nil) { directory in
      prepared = aether_ios_prepare_qlie_saves(directory.path, storage.path, AppDelegate.managedLibrary.path) != 0
    }
    return prepared
  }

  private func syncGame(_ location: AppDelegate.GameLocation, runtime: String?, selectedFile: String?,
                        includeDedicated: Bool = false) -> AppleSaveSyncGame? {
    guard AetherCloudSaveSync.containerIdentifier != nil, let runtime,
          (includeDedicated && ["tyranoscript", "renpy"].contains(runtime)) || Self.providers().contains(runtime)
    else { return nil }
    return location.automaticSaveSyncGame(runtime: runtime, selectedFile: selectedFile,
                                         inside: AppDelegate.managedLibrary)
  }

  func makeDedicatedSaveSession() -> DedicatedSaveSession { DedicatedSaveSession(playback: self) }

  private func reserveDedicated(_ owner: DedicatedSaveSession, completion: @escaping (String?) -> Void) {
    queue.async {
      let code: String?
      if owner.closed { code = "launch_cancelled" }
      else if !self.canStartStorageWork { code = "save_sync_busy" }
      else {
        self.saveSyncSession = SaveSyncSession(dedicated: owner.id)
        code = nil
      }
      DispatchQueue.main.async { completion(code) }
    }
  }

  private func prepareDedicated(_ owner: DedicatedSaveSession, runtime: String, grant: AppleGameGrant,
                                savedata: URL, allowAutomaticSync: Bool, onSyncing: (() -> Void)?,
                                completion: @escaping (String?) -> Void) {
    queue.async {
      func reply(_ code: String?) { DispatchQueue.main.async { completion(code) } }
      guard let session = self.saveSyncSession, session.dedicated == owner.id, session.stage == .reserved else {
        reply("launch_cancelled")
        return
      }
      session.grant = grant
      let location = AppDelegate.GameLocation(scopeURL: grant.url)
      do {
        guard allowAutomaticSync,
              let game = self.syncGame(location, runtime: runtime, selectedFile: nil, includeDedicated: true),
              try game.enabled() else {
          session.stage = .untracked
          reply(nil)
          return
        }
        let prepared = savedata.standardizedFileURL.resolvingSymlinksInPath().path
        guard prepared == game.saves.standardizedFileURL.resolvingSymlinksInPath().path else {
          self.closeSaveSync(session)
          reply("save_location_changed")
          return
        }
        session.validateRoute = { [weak self] in
          self?.syncGame(location, runtime: runtime, selectedFile: nil, includeDedicated: true) == game
        }
        self.startSaveSync(session, game: game, onSyncing: onSyncing) { code, _ in reply(code) }
      } catch {
        self.closeSaveSync(session)
        reply("save_sync_failed")
      }
    }
  }

  private func closeDedicated(_ owner: DedicatedSaveSession) {
    queue.async {
      owner.closed = true
      guard let session = self.saveSyncSession, session.dedicated == owner.id else { return }
      self.closeSaveSync(session)
    }
  }

  private func startSaveSync(_ session: SaveSyncSession, game: AppleSaveSyncGame, onSyncing: (() -> Void)?,
                             completion: @escaping (String?, String?) -> Void) {
    session.stage = .preparing
    session.preparation = completion
    let started = AetherCloudSaveSync.shared.begin(.start, path: game.saves.path, game: game.name,
                                                   bank: game.bank, cancellation: session.cancellation) { [weak self] event in
      guard let self else { return }
      self.queue.async { self.saveSyncEvent(event, session: session) }
    }
    if !started {
      session.preparation = nil
      session.stage = .reserved
      closeSaveSync(session)
      completion("save_sync_busy", nil)
    } else if let onSyncing {
      DispatchQueue.main.async(execute: onSyncing)
    }
  }

  private func saveSyncEvent(_ event: AetherCloudSaveSync.Event, session: SaveSyncSession) {
    guard saveSyncSession === session else { return }
    if event.status == .syncError {
      if session.stage == .tracking { notifySyncFailure(event) }
      return
    }
    guard let completion = session.preparation else { return }
    session.preparation = nil
    let validateRoute = session.validateRoute
    session.validateRoute = nil
    if session.stage == .cancelling {
      if event.status == .ready { finishSaveSync(session, action: .disable) }
      else { saveSyncSession = nil }
      completion("launch_cancelled", nil)
    } else if event.status != .ready {
      saveSyncSession = nil
      completion("save_sync_failed", event.error)
    } else if validateRoute?() == false {
      finishSaveSync(session, action: .disable)
      completion("save_location_changed", nil)
    } else {
      session.stage = .tracking
      completion(nil, nil)
    }
  }

  private func closeSaveSync(_ session: SaveSyncSession) {
    switch session.stage {
    case .reserved, .untracked:
      saveSyncSession = nil
    case .preparing:
      session.stage = .cancelling
      session.cancellation.cancel()
    case .tracking:
      finishSaveSync(session, action: .stop)
    case .cancelling, .finishing:
      break
    }
  }

  private func finishSaveSync(_ session: SaveSyncSession, action: AetherCloudSaveSync.Action) {
    session.stage = .finishing
    // The callback holds the session grant until the final cloud command completes.
    _ = AetherCloudSaveSync.shared.begin(action) { [weak self] event in
      guard let self else { return }
      self.queue.async {
        guard self.saveSyncSession === session else { return }
        self.saveSyncSession = nil
        self.notifySyncFailure(event)
      }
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
      if paused { self.releaseSiglusInput() }
      self.userPaused = paused
      let updated = self.updatePause()
      let reply = updated ? nil : self.error()
      DispatchQueue.main.async { result(reply) }
    }
  }

  func setOutputViewport(session: UInt64, width: UInt32, height: UInt32, result: @escaping FlutterResult) {
    guard isCurrentPresentationSession(session) else { result(false); return }
    queue.async {
      guard self.generation == session, self.textureID != nil, let player = self.player else {
        self.complete(result, false)
        return
      }
      if self.outputViewport.width != width || self.outputViewport.height != height {
        let size = aether_frame_output_size(width: width, height: height)
        self.outputViewport = size
        self.onRuntimeThread { aether_runtime_playback_set_output_viewport(player, size) }
        self.refreshFrame = true
        if self.lastFrame != nil { self.publishFrame() }
      }
      DispatchQueue.main.async {
        result(self.isCurrentPresentationSession(session))
      }
    }
  }

  func close(_ result: @escaping FlutterResult) {
    queue.async {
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
      event.delta_x = values["deltaX"]?.doubleValue ?? 0
      event.delta_y = values["deltaY"]?.doubleValue ?? values["scroll"]?.doubleValue ?? 0
      event.button = values["button"]?.int32Value ?? 0
      event.pointer_id = values["pointer"]?.int32Value ?? 0
      event.modifiers = values["modifiers"]?.int32Value ?? 0
      if values["cancelled"]?.boolValue == true {
        event.modifiers |= Int32(ENGINE_INPUT_MODIFIER_POINTER_CANCEL.rawValue)
      }
      if self.runtime == "siglus" {
        guard self.acceptsSiglusInput else { return }
        switch event.type {
        case ENGINE_INPUT_EVENT_KEY_DOWN.rawValue, ENGINE_INPUT_EVENT_KEY_UP.rawValue:
          self.siglusKeys?.keyboard(event.key_code, down: event.type == ENGINE_INPUT_EVENT_KEY_DOWN.rawValue,
                                    modifiers: event.modifiers)
          return
        case ENGINE_INPUT_EVENT_POINTER_DOWN.rawValue:
          self.siglusPointers.insert(SiglusPointer(id: event.pointer_id, button: event.button))
        case ENGINE_INPUT_EVENT_POINTER_UP.rawValue:
          if event.modifiers & Int32(ENGINE_INPUT_MODIFIER_POINTER_CANCEL.rawValue) != 0 {
            self.cancelSiglusPointers()
            return
          }
          self.siglusPointers.remove(SiglusPointer(id: event.pointer_id, button: event.button))
        default: break
        }
      }
      self.sendInput(event)
    }
  }

  private func sendInput(_ incoming: engine_input_event_t) {
    var event = incoming
    onRuntimeThread { aether_runtime_playback_input(self.player, &event) }
  }

  private var needsPlatformReady: Bool {
    pendingArtemisSelection || runtime == "softpal" || runtime == "kaguya" || runtime == "systemc" || runtime == "escude" ||
      runtime == "yuris" || runtime == "catsystem2" || runtime == "artemis" || runtime == "advhd" ||
      runtime == "majiro" || runtime == "exhibit" || runtime == "siglus" || runtime == "xsystem4" ||
      runtime == "qlie" || isVisualArtsLegacy
  }

  private var isVisualArtsLegacy: Bool {
    supportsVisualArtsTextInput || runtime == "uk2"
  }

  private var supportsVisualArtsTextInput: Bool {
    runtime == "avg32" || runtime == "reallive"
  }

  func platformReady(_ session: UInt64?) {
    queue.async {
      guard self.needsPlatformReady, session == self.generation, !self.platformIsReady else { return }
      self.platformIsReady = true
      if let key = self.exhibitAspectKey,
         let mode = UserDefaults.standard.string(forKey: key), Self.exhibitAspectModes.contains(mode) {
        self.sendRuntimeEvent("runtimeAspectMode", arguments: ["mode": mode])
      }
    }
  }

  func softPalNameChanged(_ session: UInt64, value: String) {
    queue.async {
      guard self.runtime == "softpal", self.platformIsReady, self.generation == session else { return }
      self.submitRuntimeResponse("softpal_name_editor", value)
    }
  }

  func requestMajiroFormPreview(_ session: UInt64, slot: Int, requestID: Int) {
    queue.async {
      guard self.generation == session, self.majiroFormActive, slot >= 0 else { return }
      self.majiroFormPreview = (slot, requestID)
      self.submitRuntimeResponse("runtime_form", "{\"preview\":\(slot)}")
    }
  }

  func majiroWindowCommand(_ session: UInt64, command: String) {
    queue.async {
      guard self.generation == session, self.runtime == "majiro", self.platformIsReady else { return }
      self.submitRuntimeResponse("majiro_window_menu", command)
    }
  }

  func xsystemModifier(_ fields: [String: Any]?, result: @escaping FlutterResult) {
    guard let fields, let session = fields["session"] as? NSNumber,
          let operation = fields["operation"] as? String,
          let payload = (fields["payload"] ?? "") as? String,
          let profile = (fields["profile"] ?? "") as? String,
          [operation, payload, profile].allSatisfy({ !$0.utf8.contains(0) }) else {
      result(["ok": false])
      return
    }
    let expectedGeneration = session.uint64Value
    queue.async {
      guard self.generation == expectedGeneration else {
        self.complete(result, ["ok": false])
        return
      }
      let reply: [String: Any] = self.onRuntimeThread {
        var snapshot: UnsafePointer<CChar>?
        let ok = aether_runtime_playback_xsystem_modifier(self.player, operation, payload, profile, &snapshot)
        var response: [String: Any] = ["ok": ok]
        if ok, let snapshot {
          let bytes = Data(bytes: snapshot, count: strlen(snapshot))
          if let state = (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any] {
            response["state"] = state
          }
        }
        return response
      }
      DispatchQueue.main.async {
        result(self.isCurrentPresentationSession(expectedGeneration) ? reply : ["ok": false])
      }
    }
  }

  func editGameText(_ fields: [String: Any]?, result: @escaping FlutterResult) {
    guard let fields, let session = fields["session"] as? NSNumber,
          let revision = fields["revision"] as? NSNumber,
          let replacement = fields["replacement"] as? String,
          let start = Self.textOffset(fields["replaceStart"]), let end = Self.textOffset(fields["replaceEnd"]),
          let base = Self.textOffset(fields["selectionStart"]), let extent = Self.textOffset(fields["selectionEnd"]) else {
      result(nil)
      return
    }
    queue.async {
      var snapshot: [String: Any]?
      if self.generation == session.uint64Value,
         self.runtime == "kirikiri" || self.supportsVisualArtsTextInput || self.runtime == "nexas",
         self.foreground, !self.userPaused {
        snapshot = self.onRuntimeThread {
          replacement.utf8CString.withUnsafeBufferPointer { text in
            var edit = aether_runtime_text_edit()
            edit.revision = revision.uint64Value
            edit.replace_start = start
            edit.replace_end = end
            edit.replacement_utf8 = text.baseAddress
            edit.replacement_utf8_bytes = text.count - 1
            edit.selection_start = base
            edit.selection_end = extent
            return aether_runtime_playback_edit_text(self.player, &edit) ? self.readGameTextInput() : nil
          }
        }
      }
      let reply = snapshot
      DispatchQueue.main.async { result(reply) }
    }
  }

  private static func textOffset(_ value: Any?) -> Int32? {
    guard let number = value as? NSNumber else { return nil }
    return Int32(exactly: number.int64Value)
  }

  // The borrowed native string must be copied before leaving the runtime thread.
  private func readGameTextInput() -> [String: Any]? {
    var state = aether_runtime_text_input_state()
    guard aether_runtime_playback_get_text_input(player, &state) else { return nil }
    var reply: [String: Any] = [
      "revision": state.revision, "imeActive": state.ime_active,
      "attention": state.attention_point_valid, "x": state.attention_x, "y": state.attention_y,
      "canEdit": state.can_edit, "selectionStart": state.selection_start, "selectionEnd": state.selection_end,
    ]
    if state.text_available, let text = state.text_utf8 {
      let bytes = UnsafeRawPointer(text).assumingMemoryBound(to: UInt8.self)
      reply["text"] = String(decoding: UnsafeBufferPointer(start: bytes, count: state.text_utf8_bytes), as: UTF8.self)
    }
    return reply
  }

  private func publishGameTextInput() {
    guard let state = onRuntimeThread({ self.readGameTextInput() }),
          !NSDictionary(dictionary: lastGameTextInput ?? [:]).isEqual(to: state) else { return }
    lastGameTextInput = state
    sendRuntimeEvent("gameTextInputState", arguments: state)
  }

  private func setForeground(_ active: Bool) {
    queue.async {
      let enteringBackground = self.foreground && !active
      self.foreground = active
      if !active { self.releaseSiglusInput() }
      _ = self.updatePause()
      if enteringBackground, let session = self.saveSyncSession, session.stage == .tracking {
        _ = AetherCloudSaveSync.shared.begin(.flush) { [weak self] event in
          guard let self else { return }
          self.queue.async {
            if self.saveSyncSession === session, session.stage == .tracking { self.notifySyncFailure(event) }
          }
        }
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
    let paused = userPaused || !foreground || majiroManualPending
    return onRuntimeThread { aether_runtime_playback_set_paused(self.player, paused) }
  }

  private func openSession(_ location: AppDelegate.GameLocation, selectedFile: String?, previousRuntime: String?,
                           startupScript: String?, priorGamePath: String?, storage: URL, pluginLoadMode: String?,
                           rendering: RenderPreferences) -> Any {
    guard let registry, let player else {
      closeSession()
      return error("Could not create the game session.")
    }
    let scopeURL = location.scopeURL
    let font = Bundle.main.path(forResource: "aetherkiri-runtime-cjk", ofType: "otf")
    var started = false
    var route: [String: String]?
    var gameFileScaling: String?
    var coordinationError: NSError?
    NSFileCoordinator().coordinate(readingItemAt: scopeURL, options: [], error: &coordinationError) { root in
      guard let readable = location.item(in: root) else { return }
      started = onRuntimeThread {
        aether_runtime_playback_set_kirikiri_plugin_load_mode(player, pluginLoadMode)
        let opened = aether_runtime_playback_open_game_with_startup_script(player, readable.path,
          location.directFile == nil ? (selectedFile ?? "") : "", storage.path, font ?? "",
          AppDelegate.managedLibrary.path, previousRuntime ?? "", location.priorRoot(priorGamePath) ?? "", startupScript)
        if opened {
          aether_runtime_playback_set_output_sampling(player, rendering.scalingOverride, rendering.defaultScaling)
          aether_runtime_playback_set_output_resolution(player, rendering.resolutionOverride, rendering.defaultResolution)
          aether_runtime_playback_set_frame_enhancement(player, rendering.frameEnhancement, rendering.appFrameEnhancement)
          self.frameEnhancementRequested = aether_runtime_playback_frame_enhancement_requested(player)
          self.ensureOutputRenderer(player)
        }
        return opened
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
      if started, let name = aether_runtime_playback_game_scaling(player) {
        gameFileScaling = String(cString: name)
      }
      if started, route?["runtime"] == "qlie" {
        qlieFontLocations = (readable, storage.appendingPathComponent("qlie_fonts", isDirectory: true))
      }
      if started, route?["runtime"] == "majiro" {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: readable.path, isDirectory: &isDirectory) {
          let root = isDirectory.boolValue ? readable : readable.deletingLastPathComponent()
          majiroGameRoot = root.resolvingSymlinksInPath().standardizedFileURL
        }
      }
    }
    guard started else {
      let failure = error(coordinationError?.localizedDescription, route: route)
      closeSession()
      return failure
    }
    self.runtime = route?["runtime"]
    // A mixed directory can open Artemis asynchronously behind a KiriKiri library card.
    // Request the UI handshake now so even the boot script can show a modal.
    pendingArtemisSelection = runtime == "kirikiri" && location.directFile == nil &&
      (selectedFile ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
      Self.providers().contains("artemis")
    if runtime == "exhibit" {
      exhibitAspectKey = "exhibit.aspect." + (priorGamePath ?? location.scopeURL.standardizedFileURL.path)
    }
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
    if runtime == "minori", let font { reply["overlayFontPath"] = font }
    if needsPlatformReady { reply["requiresPlatformReady"] = true }
    if runtime == "siglus" {
      startSiglusInput()
      reply["siglusPad"] = true
    }
    if let route { reply["route"] = route }
    if let gameFileScaling { reply["gameFileScaling"] = gameFileScaling }
    return reply
  }

  private func closeSession() {
    generationLock.lock()
    generation &+= 1
    generationLock.unlock()
    if runtime == "siglus" {
      releaseSiglusInput()
      siglusKeys = nil
      siglusControllerBlocked = false
      siglusRequest = nil
      siglusSharePNG = nil
      DispatchQueue.main.async { [weak self] in
        self?.siglusControllers?.stop()
        self?.siglusControllers = nil
        self?.siglusPresentation.cancel()
      }
    }
    platformIsReady = false
    pendingArtemisSelection = false
    lastGameTextInput = nil
    qlieFontLocations = nil
    majiroGameRoot = nil
    if majiroManualPending {
      majiroManualPending = false
      DispatchQueue.main.async { [weak self] in self?.majiroManualPreview?.cancel() }
    }
    majiroFormActive = false
    majiroFormPreview = nil
    exhibitAspectKey = nil
    softPalHttpTask?.cancel()
    softPalHttpTask = nil
    if runtimeFilePending {
      runtimeFilePending = false
      DispatchQueue.main.async { [cancelRuntimeFile] in cancelRuntimeFile?() }
    }
    timer?.cancel()
    timer = nil
    // Majiro commits open text exports during native close.
    onRuntimeThread { aether_runtime_playback_close(self.player) }
    runtime = nil
    if let session = saveSyncSession, session.dedicated == nil { closeSaveSync(session) }
    for file in runtimeFileScopes { file.stopAccessingSecurityScopedResource() }
    runtimeFileScopes.removeAll()
    unregisterTexture()
    textureID = nil
    texture = nil
    lastFrame = nil
    lastFrameWasSiglusMetal = false
    lastOutputSize = nil
    outputViewport = aether_frame_output_size()
    aether_frame_output_apple_renderer_destroy(outputRenderer)
    outputRenderer = nil
    frameEnhancementRequested = false
    lastFrameEnhancementActive = nil
    refreshFrame = false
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
      if pendingArtemisSelection {
        pendingArtemisSelection = false
        if onRuntimeThread({ aether_runtime_playback_uses_artemis(self.player) }) { runtime = "artemis" }
      }
      switch runtime {
      case "kirikiri":
        if foreground, !userPaused { publishGameTextInput() }
      case "xsystem4", "entisgls", "minori", "exhibit", "majiro", "siglus", "softpal", "kaguya", "systemc",
           "systemnnn", "escude", "yuris", "catsystem2", "artemis", "advhd", "avg32", "reallive", "uk2", "nexas", "qlie":
        if needsPlatformReady, !platformIsReady { break }
        if supportsVisualArtsTextInput || runtime == "nexas", foreground, !userPaused { publishGameTextInput() }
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
         ["entisgls", "exhibit", "majiro", "softpal", "kaguya", "systemc", "systemnnn"].contains(runtime ?? "") {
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
      case "runtime_cursor_visible" where isVisualArtsLegacy || runtime == "nexas":
        sendRuntimeEvent("cursorVisibility", arguments: ["visible": form != "visible=0"])
      case "runtime_popup_menu" where runtime == "kaguya":
        guard let entries = (try? JSONSerialization.jsonObject(with: Data(form.utf8))) as? [[String: Any]],
              !entries.isEmpty else {
          submitRuntimeResponse(name, "")
          continue
        }
        requestRuntimePrompt("runtimePopupMenu", operation: name, arguments: ["entries": entries]) {
          ($0 as? String) ?? ""
        }
      case "runtime_aspect_mode" where runtime == "systemc" || runtime == "advhd" || runtime == "exhibit":
        sendRuntimeEvent("runtimeAspectMode", arguments: ["mode": form])
      case "escude.dialog" where runtime == "escude":
        requestEscudeDialog(form, operation: name)
      case "yuris.dialog" where runtime == "yuris":
        requestYurisDialog(form, operation: name)
      case "yuris.toolbar" where runtime == "yuris":
        submitRuntimeResponse(name, form)
      case "clipboard.set" where runtime == "yuris":
        DispatchQueue.main.async { UIPasteboard.general.string = form }
      case "call_native" where runtime == "artemis":
        submitRuntimeResponse(name, "result=")
      case "purchase" where runtime == "artemis":
        submitRuntimeResponse(name, "result=-1&title=&description=&price=&token=" +
          "&error_response=-1&error_message=In%20App%20Billing%20is%20unavailable")
      case "dialog" where runtime == "catsystem2" || runtime == "artemis":
        requestRuntimePrompt("runtimePlatformDialog", operation: name, arguments: [
          "argument": form, "authoredTextButtons": runtime == "artemis",
        ]) {
          ($0 as? String) ?? "result=0&text="
        }
      case "dialog":
        requestRuntimePrompt("runtimeDialog", operation: name, arguments: ["argument": form]) {
          ($0 as? Bool) == true ? "result=1&text=" : "result=0&text="
        }
      case "runtime_form" where runtime == "exhibit" || runtime == "catsystem2" ||
        runtime == "majiro" || runtime == "systemc":
        majiroFormActive = runtime == "majiro"
        majiroFormPreview = nil
        requestRuntimePrompt("runtimeForm", operation: name, arguments: ["argument": form]) {
          ($0 as? String) ?? #"{"result":"2","values":{}}"#
        }
      case "majiro_save_preview" where runtime == "majiro":
        guard let preview = majiroFormPreview,
              let image = (try? JSONSerialization.jsonObject(with: Data(form.utf8))) as? [String: Any],
              let slot = image["slot"] as? Int, slot == preview.slot else { continue }
        majiroFormPreview = nil
        var arguments: [String: Any] = ["slot": slot, "requestId": preview.requestID]
        arguments["png"] = image["png"] as? String
        sendRuntimeEvent("runtimeFormPreview", arguments: arguments)
      case "qlie_font_chooser" where runtime == "qlie":
        guard !runtimeFilePending else { continue }
        guard let locations = qlieFontLocations else { submitRuntimeResponse(name, ""); continue }
        chooseRuntimeDocument(["font": "1", "initial": locations.game.path + "/"]) { [weak self] _, file in
          let path = file.flatMap { Self.importQlieFont($0, to: locations.fonts) }
          self?.submitRuntimeResponse(name, path ?? "")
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
      case "runtime_display_settings" where runtime == "exhibit":
        requestExhibitDisplaySettings()
      case "runtime_screenshot_game" where runtime == "exhibit":
        requestGameScreenshot(filename: "Screenshot.png")
      case "majiro_window_menu" where runtime == "majiro":
        sendRuntimeEvent("majiroWindowMenu", arguments: ["argument": form])
      case "majiro_capture_picture" where runtime == "majiro":
        requestGameScreenshot(filename: "capture.png")
      case "majiro_open_manual" where runtime == "majiro":
        requestMajiroManual(form)
      case "runtime_open_url" where runtime == "exhibit" || runtime == "majiro" || runtime == "systemnnn",
           "escude.shell" where runtime == "escude",
           "open_browser" where runtime == "yuris" || runtime == "artemis":
        requestRuntimeURL(form)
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
      case "majiro_external_load" where runtime == "majiro":
        // File providers can report .sav documents under a different content type.
        requestRuntimeFile(["initial": form], operation: name) { $0 ?? "" }
      case "majiro_external_save" where runtime == "majiro",
           "majiro_export_text" where runtime == "majiro":
        requestRuntimeFile([
          "save": "1",
          "initial": form,
          "extension": name == "majiro_export_text" ? "txt" : "sav",
        ], operation: name) { $0 ?? "" }
      case "text_input" where runtime == "minori" || runtime == "yuris" || runtime == "qlie":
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

  private func isCurrentPresentationSession(_ session: UInt64) -> Bool {
    generationLock.lock()
    defer { generationLock.unlock() }
    return generation == session
  }

  private static func runtimeWebURL(_ argument: String) -> URL? {
    guard let url = URL(string: argument), let scheme = url.scheme?.lowercased(),
          ["http", "https"].contains(scheme), let host = url.host, !host.isEmpty else { return nil }
    return url
  }

  private func requestRuntimeURL(_ argument: String) {
    guard let url = Self.runtimeWebURL(argument) else { return }
    let session = generation
    DispatchQueue.main.async { [weak self] in
      guard self?.isCurrentPresentationSession(session) == true,
            UIApplication.shared.applicationState == .active else { return }
      UIApplication.shared.open(url)
    }
  }

  private static func majiroManualURL(_ path: String, in root: URL) -> URL? {
    guard path.hasPrefix("/") else { return nil }
    let file = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
    let components = file.pathComponents
    let rootComponents = root.pathComponents
    guard components.count > rootComponents.count, components.starts(with: rootComponents),
          ["txt", "htm", "html", "pdf", "rtf", "hlp", "chm"].contains(file.pathExtension.lowercased()),
          (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
    return file
  }

  private func requestMajiroManual(_ path: String) {
    guard foreground, !majiroManualPending, !runtimeFilePending,
          let root = majiroGameRoot, let file = Self.majiroManualURL(path, in: root) else { return }
    majiroManualPending = true
    guard updatePause() else {
      majiroManualPending = false
      return
    }
    let session = generation
    DispatchQueue.main.async { [weak self] in
      guard let self, self.isCurrentPresentationSession(session) else { return }
      guard self.majiroManualPreview == nil, let presenter = self.runtimePresenter?(),
            UIApplication.shared.applicationState == .active,
            presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil,
            !presenter.isBeingDismissed, !presenter.isBeingPresented else {
        self.finishMajiroManual(session)
        return
      }
      let preview = MajiroManualPreview(file: file) { [weak self] in
        self?.majiroManualPreview = nil
        self?.finishMajiroManual(session)
      }
      self.majiroManualPreview = preview
      preview.present(from: presenter)
    }
  }

  private func finishMajiroManual(_ session: UInt64) {
    queue.async {
      guard self.generation == session else { return }
      self.majiroManualPending = false
      _ = self.updatePause()
    }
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

  private var acceptsSiglusInput: Bool {
    runtime == "siglus" && platformIsReady && foreground && !userPaused && siglusRequest == nil
  }

  private func startSiglusInput() {
    siglusKeys = SiglusKeyState { [weak self] key, down, modifiers in
      var event = engine_input_event_t()
      event.struct_size = UInt32(MemoryLayout<engine_input_event_t>.size)
      event.type = down ? ENGINE_INPUT_EVENT_KEY_DOWN.rawValue : ENGINE_INPUT_EVENT_KEY_UP.rawValue
      event.key_code = key
      event.modifiers = modifiers
      self?.sendInput(event)
    }
    let session = generation
    DispatchQueue.main.async { [weak self] in
      self?.siglusControllers = SiglusControllerMonitor(button: { [weak self] device, button, down in
        self?.queue.async { [weak self] in
          guard let self, self.generation == session, self.acceptsSiglusInput,
                !self.siglusControllerBlocked else { return }
          self.siglusKeys?.button(device: device, control: button, button: button, down: down)
        }
      }, axis: { [weak self] device, axis, value in
        self?.queue.async { [weak self] in
          guard let self, self.generation == session else { return }
          self.siglusKeys?.controllerAxis(
            device: device, axis: axis, value: value,
            negative: axis == 0 ? 13 : 11, positive: axis == 0 ? 14 : 12,
            enabled: self.acceptsSiglusInput, blocked: self.siglusControllerBlocked)
        }
      }, disconnect: { [weak self] device in
        self?.queue.async { [weak self] in
          guard let self, self.generation == session else { return }
          self.siglusKeys?.releaseDevice(device)
        }
      })
    }
  }

  func setSiglusControllerBlocked(_ session: UInt64, blocked: Bool) {
    queue.async {
      guard self.generation == session, self.runtime == "siglus",
            self.siglusControllerBlocked != blocked else { return }
      self.siglusControllerBlocked = blocked
      if blocked { self.siglusKeys?.releasePhysical() }
    }
  }

  func siglusPad(_ session: UInt64, button: Int?, down: Bool) {
    queue.async {
      guard self.generation == session, self.runtime == "siglus" else { return }
      if let button {
        if self.acceptsSiglusInput { self.siglusKeys?.virtualButton(button, down: down) }
      } else {
        self.siglusKeys?.releaseVirtual()
      }
    }
  }

  private func releaseSiglusInput() {
    siglusKeys?.releaseAll()
    cancelSiglusPointers()
  }

  private func cancelSiglusPointers() {
    let held = siglusPointers
    siglusPointers.removeAll()
    var event = engine_input_event_t()
    event.struct_size = UInt32(MemoryLayout<engine_input_event_t>.size)
    event.type = ENGINE_INPUT_EVENT_POINTER_UP.rawValue
    event.modifiers = Int32(ENGINE_INPUT_MODIFIER_POINTER_CANCEL.rawValue)
    for pointer in held {
      event.pointer_id = pointer.id
      event.button = pointer.button
      sendInput(event)
    }
  }

  private func handleSiglusRequest(_ operation: String, form: String) {
    let fields = (URLComponents(string: "?" + form.replacingOccurrences(of: "+", with: "%20"))?.queryItems ?? [])
      .reduce(into: [String: String]()) { $0[$1.name] = $1.value }
    switch operation {
    case "siglus_cursor_visible":
      sendRuntimeEvent("cursorVisibility", arguments: ["visible": fields["visible"] != "0"])
    case "siglus_window_state":
      var arguments: [String: Any] = ["fullscreen": fields["mode"] == "1"]
      arguments["width"] = fields["width"].flatMap { Int($0) }
      arguments["height"] = fields["height"].flatMap { Int($0) }
      sendRuntimeEvent("siglusWindow", arguments: arguments)
    case "siglus_open_target":
      if let target = fields["target"], let url = URL(string: target),
         ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, !host.isEmpty {
        DispatchQueue.main.async { UIApplication.shared.open(url) }
      }
    case "siglus_capture_file", "siglus_tweet", "siglus_joypad_config":
      guard siglusRequest == nil, let id = fields["id"].flatMap({ UInt64($0) }) else { return }
      releaseSiglusInput()
      let request = SiglusRequest(session: generation, id: id, operation: operation)
      siglusRequest = request
      switch operation {
      case "siglus_capture_file": requestSiglusCapture(request, fields: fields)
      case "siglus_tweet": requestSiglusShare(request, text: fields["text"] ?? "")
      default: requestSiglusBindings(request)
      }
    case "siglus_mouse_warp":
      // iOS owns the pointer position. The VM already updates its game coordinates.
      break
    default:
      break
    }
  }

  private func finishSiglusRequest(_ request: SiglusRequest, file: URL? = nil) {
    guard request == siglusRequest else { return }
    siglusRequest = nil
    siglusSharePNG = nil
    var reply = "id=\(request.id)"
    if let path = file?.path.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
      reply += "&path=" + path
    }
    submitRuntimeResponse(request.operation, reply)
  }

  private func requestSiglusCapture(_ request: SiglusRequest, fields: [String: String]) {
    let saving = fields["save"] == "1"
    guard let ext = fields["extension"], ext == "bmp" || (saving && ext == "png"),
          !runtimeFilePending, let chooseRuntimeFile else {
      finishSiglusRequest(request)
      return
    }
    var options = fields
    options["initial"] = fields["path"] ?? "capture.\(ext)"
    runtimeFilePending = true
    DispatchQueue.main.async { [weak self, options] in
      chooseRuntimeFile(options) { resource, destination in
        self?.queue.async { [weak self] in
          guard let self, self.siglusRequest == request else { return }
          self.runtimeFilePending = false
          guard let resource, let destination else { self.finishSiglusRequest(request); return }
          // The VM reads or writes the file synchronously while completing the
          // request. Hold the scope and coordinate access until that call returns.
          let scoped = resource.startAccessingSecurityScopedResource()
          defer { if scoped { resource.stopAccessingSecurityScopedResource() } }
          let coordinator = NSFileCoordinator()
          var error: NSError?
          if saving {
            coordinator.coordinate(writingItemAt: destination, options: .forReplacing, error: &error) {
              self.finishSiglusRequest(request, file: $0)
            }
          } else {
            coordinator.coordinate(readingItemAt: destination, options: .withoutChanges, error: &error) { file in
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
              let readable = values?.isRegularFile == true && (values?.fileSize ?? Int.max) <= 128 * 1024 * 1024
              self.finishSiglusRequest(request, file: readable ? file : nil)
            }
          }
          if let error { NSLog("Siglus capture: %@", error.localizedDescription) }
          self.finishSiglusRequest(request)
        }
      }
    }
  }

  private func requestSiglusBindings(_ request: SiglusRequest) {
    let bindings = siglusKeys?.bindings ?? SiglusKeyState.defaults
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.channel.invokeMethod("siglusBindings", arguments: [
        "session": request.session, "bindings": bindings, "devices": self.siglusControllers?.deviceNames ?? [],
      ]) { [weak self] reply in
        self?.queue.async { [weak self] in
          guard let self, self.siglusRequest == request else { return }
          if let values = reply as? [Int] { self.siglusKeys?.saveBindings(values) }
          self.finishSiglusRequest(request)
        }
      }
    }
  }

  private func requestSiglusShare(_ request: SiglusRequest, text: String) {
    var arguments: [String: Any] = ["session": request.session, "text": text]
    siglusSharePNG = siglusPreviewPNG()
    if let png = siglusSharePNG {
      arguments["preview"] = FlutterStandardTypedData(bytes: png)
      arguments["previewId"] = String(request.id)
    }
    DispatchQueue.main.async { [weak self, arguments] in
      self?.channel.invokeMethod("siglusShare", arguments: arguments) { [weak self] reply in
        let edited = (reply as? [String: Any])?["text"] as? String
        let includeCapture = (reply as? [String: Any])?["image"] as? Bool == true
        self?.queue.async { [weak self] in
          guard let self, self.siglusRequest == request else { return }
          // The composer can leave Flutter's text input active while UIKit
          // dismisses a Files picker. Return keyboard ownership to the game.
          DispatchQueue.main.async { self.runtimePresenter?()?.viewIfLoaded?.endEditing(true) }
          let png = includeCapture ? self.siglusSharePNG : nil
          guard let edited, !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || png != nil else {
            self.finishSiglusRequest(request)
            return
          }
          do {
            let attachment = try png.map(SiglusPresentation.stage)
            DispatchQueue.main.async {
              self.siglusPresentation.share(edited, attachment: attachment) { _ in
                self.queue.async { self.finishSiglusRequest(request) }
              }
            }
          } catch {
            NSLog("Siglus share: %@", error.localizedDescription)
            self.finishSiglusRequest(request)
          }
        }
      }
    }
  }

  func saveSiglusPreview(_ session: UInt64, previewID: String, result: @escaping FlutterResult) {
    queue.async {
      guard let request = self.siglusRequest, request.session == session, String(request.id) == previewID,
            let png = self.siglusSharePNG else { self.complete(result, false); return }
      do {
        let file = try SiglusPresentation.stage(png)
        DispatchQueue.main.async { self.siglusPresentation.export(file, completion: result) }
      } catch {
        self.complete(result, false)
      }
    }
  }

  private func siglusPreviewPNG() -> Data? {
    let image = onRuntimeThread { () -> CGImage? in
      var frame = engine_frame_desc_t()
      guard let bytes = aether_runtime_playback_read_frame(self.player, nil, &frame),
            frame.pixel_format == ENGINE_PIXEL_FORMAT_RGBA8888.rawValue else { return nil }
      let width = Int(frame.width), height = Int(frame.height), stride = Int(frame.stride_bytes)
      guard width > 0, height > 0, stride >= width * 4, stride <= 128 * 1024 * 1024 / height,
            let provider = CGDataProvider(data: Data(bytes: bytes, count: stride * height) as CFData) else { return nil }
      return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    return image.flatMap { UIImage(cgImage: $0).pngData() }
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

  private static func importQlieFont(_ source: URL, to fonts: URL) -> String? {
    guard ["ttf", "otf"].contains(source.pathExtension.lowercased()) else { return nil }
    let scoped = source.startAccessingSecurityScopedResource()
    defer { if scoped { source.stopAccessingSecurityScopedResource() } }
    var result: String?
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: source, options: .withoutChanges, error: &error) { file in
      let limit = 32 * 1024 * 1024
      guard let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
            values.isRegularFile == true, let size = values.fileSize, (12...limit).contains(size),
            let data = try? Data(contentsOf: file), data.count == size,
            [[0, 1, 0, 0], Array("OTTO".utf8), Array("true".utf8)].contains(Array(data.prefix(4))),
            let provider = CGDataProvider(data: data as CFData),
            let font = CGFont(provider), font.numberOfGlyphs > 0 else { return }
      // The provider stores the chosen path in its settings across launches.
      let directory = fonts.appendingPathComponent(UUID().uuidString, isDirectory: true)
      let copy = directory.appendingPathComponent(source.lastPathComponent)
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: copy)
        result = copy.path
      } catch {
        try? FileManager.default.removeItem(at: directory)
      }
    }
    return result
  }

  private func requestRuntimeFile(_ fields: [String: String], operation: String,
                                  response: @escaping (String?) -> String) {
    chooseRuntimeDocument(fields) { [weak self] resource, destination in
      guard let self else { return }
      if let resource, resource.startAccessingSecurityScopedResource() {
        self.runtimeFileScopes.append(resource)
      }
      self.submitRuntimeResponse(operation, response(destination?.path))
    }
  }

  private func chooseRuntimeDocument(_ fields: [String: String],
                                     completion: @escaping (URL?, URL?) -> Void) {
    guard !runtimeFilePending, let chooseRuntimeFile else {
      completion(nil, nil)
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
          completion(resource, destination)
        }
      }
    }
  }

  private func requestExhibitDisplaySettings() {
    guard let key = exhibitAspectKey else { return }
    invokeRuntimePrompt("exhibitDisplaySettings", arguments: [:]) { [weak self] reply in
      guard let self, let choice = reply as? String else { return }
      if choice == "shortcuts" {
        self.submitRuntimeResponse("exhibit_shortcut_editor", "")
      } else if Self.exhibitAspectModes.contains(choice) {
        UserDefaults.standard.set(choice, forKey: key)
        self.sendRuntimeEvent("runtimeAspectMode", arguments: ["mode": choice])
      }
    }
  }

  private func requestGameScreenshot(filename: String) {
    guard !runtimeFilePending else { return }
    var frame = engine_frame_desc_t()
    let rgba = onRuntimeThread {
      guard let bytes = aether_runtime_playback_read_frame(self.player, nil, &frame),
            frame.stride_bytes > 0, frame.height <= (32 * 1024 * 1024) / frame.stride_bytes else {
        return nil as Data?
      }
      return Data(bytes: bytes, count: Int(frame.stride_bytes) * Int(frame.height))
    }
    // A screenshot can read a game/movie transition before the texture does.
    refreshFrame = true
    guard let rgba else {
      // The Flutter event displays the shared game screenshot error.
      sendRuntimeEvent("exhibitScreenshotFailed", arguments: [:])
      return
    }
    let session = generation
    let captured = frame
    chooseRuntimeDocument([
      "save": "1",
      "initial": filename,
      "extension": "png",
      "title": AppDelegate.localized("Save game screenshot", "保存游戏截图"),
    ]) { [weak self] resource, destination in
      guard let resource, let destination else { return }
      DispatchQueue.global(qos: .utility).async { [weak self] in
        guard !Self.writeGameScreenshot(rgba, frame: captured, resource: resource, destination: destination),
              let self else { return }
        self.queue.async {
          if self.generation == session { self.sendRuntimeEvent("exhibitScreenshotFailed", arguments: [:]) }
        }
      }
    }
  }

  private static func writeGameScreenshot(_ rgba: Data, frame: engine_frame_desc_t,
                                          resource: URL, destination: URL) -> Bool {
    guard let bytes = CGDataProvider(data: rgba as CFData),
          let image = CGImage(width: Int(frame.width), height: Int(frame.height), bitsPerComponent: 8,
                              bitsPerPixel: 32, bytesPerRow: Int(frame.stride_bytes),
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                              provider: bytes, decode: nil, shouldInterpolate: false,
                              intent: .defaultIntent),
          let png = UIImage(cgImage: image).pngData() else { return false }
    let accessed = resource.startAccessingSecurityScopedResource()
    defer { if accessed { resource.stopAccessingSecurityScopedResource() } }
    var saved = false
    var error: NSError?
    NSFileCoordinator().coordinate(writingItemAt: destination, options: .forReplacing, error: &error) { url in
      do {
        try png.write(to: url, options: .atomic)
        saved = true
      } catch {}
    }
    return saved && error == nil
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
    invokeRuntimePrompt(method, arguments: arguments) { [weak self] reply in
      guard let self else { return }
      if operation == "runtime_form", self.majiroFormActive {
        self.majiroFormActive = false
        self.majiroFormPreview = nil
      }
      self.submitRuntimeResponse(operation, response(reply))
    }
  }

  private func invokeRuntimePrompt(_ method: String, arguments: [String: Any], reply: @escaping (Any?) -> Void) {
    let session = generation
    var payload = arguments
    payload["session"] = session
    DispatchQueue.main.async { [weak self, payload] in
      self?.channel.invokeMethod(method, arguments: payload) { [weak self] value in
        guard let self else { return }
        self.queue.async {
          guard self.generation == session else { return }
          reply(value)
        }
      }
    }
  }

  private func submitRuntimeResponse(_ operation: String, _ response: String) {
    _ = onRuntimeThread {
      aether_runtime_playback_submit_platform_response(self.player, operation, response)
    }
  }

  private func ensureOutputRenderer(_ player: OpaquePointer?) {
    guard let player, outputRenderer == nil else { return }
    outputRenderer = aether_frame_output_apple_renderer_create()
    aether_runtime_playback_configure_apple_frame_output(player, outputRenderer)
  }

  private func publishFrame() {
    guard let texture, let id = textureID else { return }
    var frame = engine_frame_desc_t()
    var metalFrame: CVPixelBuffer?
    var siglusMetalFrame = false
    var frameEnhancementActive = false
    var plan = aether_frame_output_plan()
    let bytes = onRuntimeThread { () -> UnsafePointer<UInt8>? in
      func read(_ serial: UnsafePointer<UInt64>?) -> UnsafePointer<UInt8>? {
        if self.runtime == "kirikiri" || self.runtime == "artemis" {
          metalFrame = aether_runtime_playback_copy_metal_frame(self.player, serial, &frame)
          if metalFrame != nil {
            frameEnhancementActive = self.frameEnhancementRequested &&
                aether_runtime_playback_metal_enhancement_active(self.player)
            return nil
          }
        }
        if self.runtime == "siglus" {
          self.ensureOutputRenderer(self.player)
          var status = AETHER_SIGLUS_METAL_UNAVAILABLE
          metalFrame = aether_runtime_playback_copy_siglus_metal_frame(
              self.player, self.lastFrameWasSiglusMetal ? serial : nil, &frame, self.outputRenderer, &status)
          if metalFrame != nil {
            siglusMetalFrame = true
            frameEnhancementActive = self.frameEnhancementRequested &&
                aether_frame_output_apple_enhancement_active(self.outputRenderer)
            return nil
          }
          if status != AETHER_SIGLUS_METAL_UNAVAILABLE { return nil }
        }
        let bytes = aether_runtime_playback_read_frame(self.player, self.lastFrameWasSiglusMetal ? nil : serial, &frame)
        if bytes != nil {
          let size = aether_frame_output_size(width: frame.width, height: frame.height)
          plan = aether_runtime_playback_output_plan(self.player, size)
        }
        return bytes
      }
      if !self.refreshFrame, var serial = self.lastFrame?.frame_serial {
        return read(&serial)
      }
      return read(nil)
    }
    let output: aether_frame_output_size
    if let metalFrame {
      texture.publish(metalFrame)
      output = aether_frame_output_size(width: UInt32(CVPixelBufferGetWidth(metalFrame)),
                                        height: UInt32(CVPixelBufferGetHeight(metalFrame)))
    } else {
      guard let bytes else { return }
      if outputRenderer == nil { onRuntimeThread { self.ensureOutputRenderer(self.player) } }
      let sourceSize = aether_frame_output_size(width: frame.width, height: frame.height)
      output = plan.output
      guard output.width > 0, output.height > 0 else { return }
      let advanced = UInt32(AETHER_FRAME_OUTPUT_BICUBIC.rawValue | AETHER_FRAME_OUTPUT_LANCZOS.rawValue |
                            AETHER_FRAME_OUTPUT_METALFX_SPATIAL.rawValue)
      let sameSize = output.width == sourceSize.width && output.height == sourceSize.height
      if sameSize && plan.sampling & advanced == 0 && !aether_frame_output_apple_has_enhancement(outputRenderer) {
        guard texture.update(bytes, width: frame.width, height: frame.height, stride: frame.stride_bytes)
        else { return }
      } else {
        let stride = Int(frame.stride_bytes)
        var source = aether_frame_output_source(pixels: bytes, byte_count: stride * Int(frame.height),
                                                stride_bytes: stride, size: sourceSize)
        guard texture.update(width: output.width, height: output.height, render: { pixels in
          aether_frame_output_apple_render(outputRenderer, &source, pixels, plan, false)
        }) else { return }
        frameEnhancementActive = frameEnhancementRequested &&
            aether_frame_output_apple_enhancement_active(outputRenderer)
      }
    }
    let resized = lastFrame?.width != frame.width || lastFrame?.height != frame.height ||
                  lastOutputSize?.width != output.width || lastOutputSize?.height != output.height
    refreshFrame = false
    lastFrame = frame
    lastFrameWasSiglusMetal = siglusMetalFrame
    lastOutputSize = output
    let enhancementChanged = frameEnhancementRequested && lastFrameEnhancementActive != frameEnhancementActive
    let enhancementStatus = frameEnhancementActive ? "active" : "fallback"
    if enhancementChanged { lastFrameEnhancementActive = frameEnhancementActive }
    let session = generation
    let size = ["width": frame.width, "height": frame.height,
                "outputWidth": output.width, "outputHeight": output.height]
    DispatchQueue.main.async { [weak self, weak registry, channel] in
      guard self?.isCurrentPresentationSession(session) == true else { return }
      registry?.textureFrameAvailable(id)
      if resized { channel.invokeMethod("frameSize", arguments: size) }
      if enhancementChanged {
        channel.invokeMethod("frameEnhancementStatus", arguments: ["session": session, "status": enhancementStatus])
      }
    }
  }

  private func error(_ message: String? = nil, route: [String: String]? = nil) -> FlutterError {
    let detail = aether_runtime_playback_error(player).map { String(cString: $0) }
    return FlutterError(code: "runtime_player", message: message ?? detail ?? "Could not play the game.",
                        details: route)
  }
}

private final class MajiroManualPreview: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
  private let controller = QLPreviewController()
  private let item: NSURL
  private var completion: (() -> Void)?

  init(file: URL, completion: @escaping () -> Void) {
    item = file as NSURL
    self.completion = completion
    super.init()
    controller.modalPresentationStyle = .fullScreen
    controller.dataSource = self
    controller.delegate = self
  }

  func present(from presenter: UIViewController) {
    // Quick Look provides its standard error UI for formats unavailable on this device.
    presenter.present(controller, animated: true)
  }

  func cancel() {
    if (controller.isBeingPresented || controller.isBeingDismissed),
       let transition = controller.transitionCoordinator,
       transition.animate(alongsideTransition: nil, completion: { _ in self.cancel() }) { return }
    if controller.presentingViewController != nil, !controller.isBeingDismissed {
      controller.dismiss(animated: false) { self.finish() }
    } else {
      finish()
    }
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { item }

  func previewController(_ controller: QLPreviewController, shouldOpen url: URL, for item: QLPreviewItem) -> Bool {
    false
  }

  func previewControllerDidDismiss(_ controller: QLPreviewController) { finish() }

  private func finish() {
    let completion = self.completion
    self.completion = nil
    completion?()
  }
}
