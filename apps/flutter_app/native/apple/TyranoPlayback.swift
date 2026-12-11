import Foundation
#if os(iOS)
import Flutter
import UIKit
private typealias TyranoView = UIView
#else
import AppKit
import FlutterMacOS
private typealias TyranoView = NSView
#endif

final class TyranoPlayback: NSObject, FlutterPlatformViewFactory {
  static let channelName = "aether/tyrano_player"
  private let messenger: FlutterBinaryMessenger
  private let resolveLocation: ([String: String]) throws -> URL?
  private let preparations = DispatchQueue(label: "org.github.krkr2.flutter.tyrano", qos: .userInitiated)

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
      if call.method == "available" { result(true) }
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

  private func makeView(_ frame: CGRect, id: Int64, args: Any?) -> TyranoPlatformView {
    let view = TyranoPlatformView(frame: frame, channel: FlutterMethodChannel(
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
    return view
  }
}

final class AppleGameGrant {
  let url: URL
  private let scoped: Bool

  init(_ url: URL) {
    self.url = url
    scoped = url.startAccessingSecurityScopedResource()
  }

  deinit {
    if scoped { url.stopAccessingSecurityScopedResource() }
  }

  #if os(macOS)
  static func macLocation(_ args: [String: String]) throws -> URL? {
    if let encoded = args["bookmark"], let data = Data(base64Encoded: encoded) {
      var stale = false
      return try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI],
                     relativeTo: nil, bookmarkDataIsStale: &stale)
    }
    return args["path"].map { URL(fileURLWithPath: $0, isDirectory: true) }
  }
  #endif
}

private final class TyranoPreparation {
  let job = aether_tyrano_launch_job_create()

  var progress: Int? {
    let value = Int(aether_tyrano_launch_job_progress(job))
    return value >= 0 ? value : nil
  }

  func cancel() { aether_tyrano_launch_job_cancel(job) }

  deinit { aether_tyrano_launch_job_destroy(job) }
}

private final class TyranoPlatformView: TyranoView {
  private struct Failure: LocalizedError {
    let code: String
    var errorDescription: String? { code }
  }

  private let channel: FlutterMethodChannel
  private let preparation = TyranoPreparation()
  private var handle: UnsafeMutableRawPointer?
  private var game: AppleGameGrant?
  private var phase = "loading"
  private var error: String?
  private var paused = false
  #if os(macOS)
  private weak var previousResponder: NSResponder?
  #endif

  #if os(iOS)
  private var saveSession: RuntimePlayback.DedicatedSaveSession?
  private var preparingOn: DispatchQueue?
  private var allowAutomaticSync = true

  fileprivate func reserve(_ session: RuntimePlayback.DedicatedSaveSession, allowAutomaticSync: Bool,
                           then prepare: @escaping () -> Void) {
    self.saveSession = session
    self.allowAutomaticSync = allowAutomaticSync
    session.reserve { [weak self] error in
      guard let self, self.phase == "loading" else { return }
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
        self.poll()
        let preparing = self.phase == "loading" && self.handle == nil
        var state: [String: Any] = ["phase": preparing ? "preparing" : self.phase]
        if preparing, let progress = self.preparation.progress { state["progress"] = progress }
        if let error = self.error { state["error"] = error }
        result(state)
      case "setPaused":
        self.setPaused(call.arguments as? Bool == true)
        result(nil)
      case "input":
        guard let event = call.arguments as? [String: Any],
              let json = try? JSONSerialization.data(withJSONObject: event) else {
          result(FlutterError(code: "invalid_input", message: nil, details: nil))
          return
        }
        if let handle = self.handle, self.phase == "ready", !self.paused {
          aether_tyrano_input(handle, String(decoding: json, as: UTF8.self))
        }
        result(nil)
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
    preparations.async { [weak self, preparation] in
      guard self != nil else { return }
      do {
        guard let url = try resolveLocation() else { throw Failure(code: "invalid_project") }
        let game = AppleGameGrant(url)
        let launch = try Self.prepare(game.url, preparation: preparation)
        DispatchQueue.main.async { [weak self] in
          guard let self, self.phase == "loading" else { return }
          self.game = game
          #if os(iOS)
          self.preparingOn = nil
          let storage = URL(fileURLWithPath: launch.storage)
          let bank = storage.deletingLastPathComponent().deletingLastPathComponent()
          self.saveSession?.prepare(runtime: "tyranoscript", grant: game, savedata: bank,
                                    allowAutomaticSync: self.allowAutomaticSync, onSyncing: { [weak self] in
            if self?.phase == "loading" { self?.phase = "syncing" }
          }) { [weak self] error in
            guard let self, self.phase == "syncing" || self.phase == "loading" else { return }
            if let error { self.fail(error); return }
            self.phase = "loading"
            self.open(entry: launch.entry, storage: launch.storage)
          }
          #else
          self.open(entry: launch.entry, storage: launch.storage)
          #endif
        }
      } catch {
        DispatchQueue.main.async {
          self?.fail((error as? Failure)?.code ?? "invalid_project")
        }
      }
    }
  }

  required init?(coder: NSCoder) { fatalError("Tyrano must be created by the platform view factory") }

  deinit {
    channel.setMethodCallHandler(nil)
    releaseSession()
  }

  private static func prepare(_ game: URL, preparation: TyranoPreparation) throws -> (entry: String, storage: String) {
    let files = FileManager.default
    let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let user = support.appendingPathComponent("Aether ONS Preview", isDirectory: true)
    #if os(iOS)
    let documents = files.urls(for: .documentDirectory, in: .userDomainMask)[0]
    let library = documents.appendingPathComponent("Games", isDirectory: true)
    #else
    let library = support.appendingPathComponent("Games", isDirectory: true)
    #endif
    // The coordinator resolves file-provider access while the original
    // security scope stays active for all subsequent WebKit resource loads.
    var coordinationError: NSError?
    var launch: [String: String]?
    NSFileCoordinator().coordinate(readingItemAt: game, options: [], error: &coordinationError) { readable in
      guard let reply = aether_tyrano_prepare_launch_with_job(
        preparation.job, readable.path, user.path, library.path)
      else { return }
      defer { aether_tyrano_free_string(reply) }
      launch = try? JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8)) as? [String: String]
    }
    if let reason = launch?["error"] { throw Failure(code: reason) }
    guard coordinationError == nil, let entry = launch?["entry"], let storage = launch?["storage"] else {
      throw Failure(code: "invalid_project")
    }
    return (entry, storage)
  }

  private func open(entry: String, storage: String) {
    var error: UnsafeMutablePointer<CChar>?
    let parent = UInt64(UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque()))
    handle = aether_tyrano_open_in_view(parent, entry, storage, &error)
    defer { aether_tyrano_free_string(error) }
    guard let handle else {
      fail(error.map { String(cString: $0) } ?? "invalid_project")
      return
    }
    if paused { aether_tyrano_pause(handle, true) }
  }

  private func setPaused(_ value: Bool) {
    paused = value
    if let handle { aether_tyrano_pause(handle, paused) }
    #if os(iOS)
    isUserInteractionEnabled = !paused
    #else
    if paused, (window?.firstResponder as? NSView)?.isDescendant(of: self) == true {
      window?.makeFirstResponder(previousResponder)
    } else if !paused && phase == "ready" {
      window?.makeFirstResponder(subviews.first)
    }
    #endif
  }

  #if os(macOS)
  override func hitTest(_ point: NSPoint) -> NSView? {
    paused ? nil : super.hitTest(point)
  }
  #endif

  private func poll() {
    guard let handle else { return }
    while let reply = aether_tyrano_poll(handle) {
      let data = Data(String(cString: reply).utf8)
      aether_tyrano_free_string(reply)
      guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
      switch event["type"] as? String {
      case "ready":
        if phase == "loading" {
          phase = "ready"
          #if os(macOS)
          previousResponder = window?.firstResponder
          if !paused { window?.makeFirstResponder(subviews.first) }
          #endif
        }
      case "close":
        close()
        return
      case "error":
        fail(event["value"] as? String ?? "invalid_project")
        return
      default:
        break
      }
    }
  }

  private func fail(_ reason: String) {
    guard phase != "closed" else { return }
    close()
    error = reason
    phase = "error"
  }

  private func close() {
    guard phase != "closed" else { return }
    phase = "closed"
    #if os(macOS)
    let restoreFocus = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
    #endif
    releaseSession()
    #if os(macOS)
    if restoreFocus { window?.makeFirstResponder(previousResponder) }
    #endif
  }

  private func releaseSession() {
    preparation.cancel()
    if let handle {
      self.handle = nil
      aether_tyrano_close(handle)
    }
    #if os(iOS)
    if let session = saveSession {
      // Keep the reservation while a cancelled preparation can still write the shared game cache.
      if let preparingOn { preparingOn.async { session.close() } } else { session.close() }
      saveSession = nil
    }
    #endif
    game = nil
  }
}

#if os(iOS)
extension TyranoPlatformView: FlutterPlatformView {
  func view() -> UIView { self }
}
#endif
