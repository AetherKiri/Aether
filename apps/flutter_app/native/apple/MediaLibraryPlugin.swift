import CoreFoundation
import Foundation
import Metal
import UniformTypeIdentifiers
#if os(iOS)
import Flutter
import UIKit
#else
import AppKit
import FlutterMacOS
#endif

final class MediaLibraryPlugin: NSObject {
  enum Kind: String, CaseIterable {
    case video
    case flash

    var directory: String { self == .video ? "Video" : "Flash" }
  }

  private let kind: Kind
  private let queue: DispatchQueue
  private let playback: VideoPlayback?
  private let flash: FlashPlayback?
  private static let backupKey = "AetherGodotMediaBackup"
  private static let backupLock = NSLock()
  private var storageKey: String { "Aether\(kind.directory)Library" }
  private let automaticID = "automatic"
  private var pendingImport: (result: FlutterResult, action: ImportAction)?
  private var localLegacy: GodotMediaLibraryState?
  #if os(iOS)
  var presenter: (() -> UIViewController?)?
  #else
  weak var window: NSWindow?
  #endif

  init(kind: Kind, registry: FlutterTextureRegistry) {
    self.kind = kind
    queue = DispatchQueue(label: "org.github.krkr2.flutter.\(kind.rawValue)Library", qos: .userInitiated)
    playback = kind == .video ? VideoPlayback(queue: queue, registry: registry) : nil
    flash = kind == .flash && MTLCreateSystemDefaultDevice() != nil
      ? FlashPlayback(registry: registry) : nil
  }

  private struct Source: Codable {
    let id: String
    let path: String
    let bookmark: Data?
  }

  private struct State: Codable {
    var sources: [Source] = []
    var hidden: [String: Int64] = [:]
    var legacyBackup: GodotMediaLibraryState?
    var migratedRoots: Set<String>?
    var handledLegacyHidden: Set<String>?
  }

  private struct Entry: Decodable {
    let path: String
    let relative: String
    let name: String
    let fileName: String
    let isDirectory: Bool
    let modified: Int64?

    func payload(source: String, removable: Bool) -> [String: Any] {
      [
        "source": source, "relative": relative, "name": name, "fileName": fileName,
        "isDirectory": isDirectory, "removable": removable
      ]
    }
  }

  private enum CatalogError: String, Error {
    case legacy_media_unavailable
    case video_location_unavailable
    case unsupported_video
    case unsupported_flash
    case video_library_unavailable
  }

  private enum ImportAction {
    case file, folder, legacyFolder, legacyBackup

    var picksFolder: Bool { self == .folder || self == .legacyFolder }
  }

  func register(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "aether/\(kind.rawValue)_library", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let arguments = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "list":
        self.perform(result) { try self.list(arguments as? [String: String] ?? [:]) }
      case "remove":
        self.perform(result) {
          try self.remove(arguments as? [String: String] ?? [:])
          return nil
        }
      case "importFile":
        self.pick(.file, result: result)
      case "importFolder":
        self.pick(.folder, result: result)
      case "importLegacyMedia":
        self.pick(.legacyFolder, result: result)
      case "importLegacyMediaBackup":
        self.pick(.legacyBackup, result: result)
      case "playbackAvailable":
        result(self.playback != nil || self.flash != nil)
      default:
        if let flash = self.flash {
          self.handleFlash(call, arguments, flash, result)
          return
        }
        guard let playback = self.playback else {
          result(FlutterMethodNotImplemented)
          return
        }
        self.handleVideo(call, arguments, playback, result)
      }
    }
  }

  #if os(macOS)
  func finishFlash(_ completed: @escaping () -> Void) -> Bool {
    guard let flash else { return false }
    queue.async {
      flash.post {
        flash.close()
        DispatchQueue.main.async { completed() }
      }
    }
    return true
  }
  #endif

  private func handleFlash(_ call: FlutterMethodCall, _ arguments: [String: Any],
                           _ flash: FlashPlayback, _ result: @escaping FlutterResult) {
    queue.async {
      if call.method == "openFlash" {
        do {
          let media = try self.playableLocation(arguments as? [String: String] ?? [:])
          flash.post {
            let response = flash.open(media.path, from: media.root)
            DispatchQueue.main.async { result(response) }
          }
        } catch {
          let response = Self.flutterError(error)
          DispatchQueue.main.async { result(response) }
        }
        return
      }
      flash.post {
        let id = call.method == "flashState" || call.method == "closeFlash"
          ? call.arguments : arguments["textureId"]
        var response: Any?
        if flash.matches(id) {
          switch call.method {
          case "flashState": response = flash.state()
          case "pauseFlash": response = flash.setPaused(arguments["paused"] as? Bool == true)
          case "flashForeground": flash.setForeground(arguments["active"] as? Bool == true)
          case "flashInput": flash.input(arguments)
          case "closeFlash": flash.close()
          default: response = FlutterMethodNotImplemented
          }
        }
        let reply = response
        DispatchQueue.main.async { result(reply) }
      }
    }
  }

  private func handleVideo(_ call: FlutterMethodCall, _ arguments: [String: Any],
                           _ playback: VideoPlayback, _ result: @escaping FlutterResult) {
    switch call.method {
    case "openVideo":
      perform(result) {
        let media = try self.playableLocation(arguments as? [String: String] ?? [:])
        return playback.open(media.path, from: media.root, legacyPosition: media.legacyPosition)
      }
    case "videoState":
      perform(result) {
        playback.matches(call.arguments) ? playback.stateReply() : nil
      }
    case "pauseVideo":
      perform(result) {
        guard playback.matches(arguments["textureId"]) else { return nil }
        return playback.setPaused(arguments["paused"] as? Bool == true)
      }
    case "setVideoRate":
      perform(result) {
        guard playback.matches(arguments["textureId"]),
              let rate = arguments["rate"] as? NSNumber,
              CFGetTypeID(rate) != CFBooleanGetTypeID() else { return nil }
        return playback.setRate(rate.doubleValue)
      }
    case "videoForeground":
      perform(result) {
        guard playback.matches(arguments["textureId"]), let active = arguments["active"] as? Bool else {
          return nil
        }
        return playback.setForeground(active)
      }
    case "seekVideo":
      perform(result) {
        guard playback.matches(arguments["textureId"]),
              let position = arguments["position"] as? Int64 else {
          return nil
        }
        return playback.seek(position)
      }
    case "selectVideoSubtitle":
      perform(result) {
        guard playback.matches(arguments["textureId"]), let track = arguments["track"] as? Int32 else {
          return nil
        }
        return playback.selectSubtitle(track)
      }
    case "closeVideo":
      perform(result) {
        if playback.matches(call.arguments) { playback.close() }
        return nil
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func perform(_ result: @escaping FlutterResult, _ action: @escaping () throws -> Any?) {
    queue.async {
      let response: Any?
      do {
        response = try action()
      } catch {
        response = Self.flutterError(error)
      }
      DispatchQueue.main.async { result(response) }
    }
  }

  private static func flutterError(_ error: Error) -> FlutterError {
    FlutterError(code: (error as? CatalogError ?? .video_location_unavailable).rawValue,
                 message: nil, details: nil)
  }

  private func load() throws -> State {
    try migrateLegacy(readState())
  }

  private func readState() throws -> State {
    guard let data = UserDefaults.standard.data(forKey: storageKey) else { return State() }
    do {
      return try PropertyListDecoder().decode(State.self, from: data)
    } catch {
      throw CatalogError.video_library_unavailable
    }
  }

  private func save(_ state: State) throws {
    UserDefaults.standard.set(try PropertyListEncoder().encode(state), forKey: storageKey)
  }

  private func automaticRoot() throws -> URL? {
    #if os(iOS)
    let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                appropriateFor: nil, create: true)
    let root = documents.appendingPathComponent(kind.directory, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
    #else
    return nil
    #endif
  }

  private func localLegacyRoot() -> URL? {
    #if os(iOS)
    return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    #else
    guard var root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return nil
    }
    for component in ["Godot", "app_userdata", "AetherKiri"] {
      root.appendPathComponent(component, isDirectory: true)
      guard let kind = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
            kind.isDirectory == true, kind.isSymbolicLink == false else { return nil }
    }
    return root
    #endif
  }

  private func legacyRecords(_ state: State) -> [GodotMediaLibraryState] {
    if localLegacy == nil, let root = localLegacyRoot() {
      localLegacy = GodotMediaLibraryState.read(from: root, flash: kind == .flash)
    }
    let backup = Self.loadBackup()
    let selected = kind == .flash ? backup.flash : backup.video
    return [selected ?? state.legacyBackup, localLegacy].compactMap { $0 }
  }

  private static func loadBackup() -> GodotMediaLibraryBackup {
    guard let data = UserDefaults.standard.data(forKey: backupKey),
          let backup = try? PropertyListDecoder().decode(GodotMediaLibraryBackup.self, from: data) else {
      return GodotMediaLibraryBackup()
    }
    return backup
  }

  private static func saveBackup(_ incoming: GodotMediaLibraryBackup) throws {
    backupLock.lock()
    defer { backupLock.unlock() }
    var backup = loadBackup()
    if let video = incoming.video { backup.video = video }
    if let flash = incoming.flash { backup.flash = flash }
    let data = try PropertyListEncoder().encode(backup)
    UserDefaults.standard.set(data, forKey: backupKey)
  }

  #if os(macOS)
  private func managedLegacyURL(_ path: String) -> URL? {
    guard let directory = localLegacyRoot() else { return nil }
    let url = URL(fileURLWithPath: path)
    let target = url.resolvingSymlinksInPath().path
    let root = directory.resolvingSymlinksInPath().path
    // A source-list string is not a macOS file-access grant.
    guard let relative = GodotMediaLibraryState.relativePath(target, under: root),
          !relative.isEmpty else { return nil }
    return url
  }
  #endif

  private func legacyValues(
    _ original: [String: Int64], automatic: URL?
  ) -> [String: Int64] {
    guard let automatic else { return original }
    var values = original
    var conflicts = Set<String>()
    for (old, value) in original {
      guard let path = GodotMediaLibraryState.relocatedPath(old, to: automatic),
            original[path] == nil, !conflicts.contains(path) else { continue }
      if let previous = values[path], previous != value {
        values.removeValue(forKey: path)
        conflicts.insert(path)
      } else {
        values[path] = value
      }
    }
    return values
  }

  private func migrateLegacy(_ original: State) throws -> State {
    let records = legacyRecords(original)
    guard !records.isEmpty else { return original }
    var state = original
    var migrated = state.migratedRoots ?? []
    var handled = state.handledLegacyHidden ?? []
    let automatic = try automaticRoot()
    let sourcePaths = Set(records.flatMap(\.sources))
    #if os(macOS)
    var existing = Set(state.sources.compactMap { GodotMediaLibraryState.absolutePath($0.path) })
    for path in sourcePaths.sorted() where !existing.contains(path) && !migrated.contains(path) {
      guard let url = managedLegacyURL(path),
            let entry = (try? catalog(url, "", AETHER_VIDEO_INSPECT))?.first,
            let key = GodotMediaLibraryState.absolutePath(entry.path),
            !existing.contains(key), !migrated.contains(key) else { continue }
      state.sources.append(Source(id: UUID().uuidString, path: entry.path, bookmark: nil))
      existing.insert(key)
      migrated.insert(key)
    }
    #endif

    var hidden: [String: Int64] = [:]
    // An explicitly selected backup takes priority over an old local copy.
    for record in records.reversed() {
      hidden.merge(legacyValues(record.hidden, automatic: automatic)) { _, selected in selected }
    }
    if hidden.keys.contains(where: { !handled.contains($0) }) {
      var roots = state.sources.compactMap { source in
        (try? resolve(source)).map { (url: $0, id: source.id) }
      }
      if let automatic { roots.append((automatic, automaticID)) }
      for (root, id) in roots {
        guard let key = GodotMediaLibraryState.absolutePath(root.path) else { continue }
        for (path, oldTime) in hidden where !handled.contains(path) {
          guard let relative = GodotMediaLibraryState.relativePath(path, under: key),
                permitsEntry(path, source: id, state: state),
                let entry = (try? catalog(root, relative, AETHER_VIDEO_INSPECT))?.first,
                let modified = entry.modified else { continue }
          handled.insert(path)
          if modified == oldTime && state.hidden[entry.path] == nil {
            state.hidden[entry.path] = oldTime
          }
        }
      }
    }
    if migrated != (original.migratedRoots ?? []) || handled != (original.handledLegacyHidden ?? []) {
      state.migratedRoots = migrated
      state.handledLegacyHidden = handled
      try save(state)
    }
    return state
  }

  private func resolve(_ source: Source) throws -> URL {
    guard let bookmark = source.bookmark else {
      #if os(macOS)
      if let managed = managedLegacyURL(source.path) { return managed }
      #endif
      throw CatalogError.video_location_unavailable
    }
    var stale = false
    #if os(iOS)
    let options: URL.BookmarkResolutionOptions = [.withoutUI]
    #else
    let options: URL.BookmarkResolutionOptions = [.withSecurityScope, .withoutUI]
    #endif
    return try URL(resolvingBookmarkData: bookmark, options: options,
                   relativeTo: nil, bookmarkDataIsStale: &stale)
  }

  private func withAccess<T>(_ url: URL, _ operation: () throws -> T) rethrows -> T {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    return try operation()
  }

  private func catalog(_ url: URL, _ relative: String, _ mode: aether_video_query) throws -> [Entry] {
    try withAccess(url) {
      let result = kind == .video ? aether_video_catalog(url.path, relative, mode)
                                  : aether_flash_catalog(url.path, relative, mode)
      guard let result else {
        throw CatalogError.video_location_unavailable
      }
      defer { aether_video_catalog_free(result) }
      let data = Data(bytes: result, count: strlen(result))
      return try JSONDecoder().decode([Entry].self, from: data)
    }
  }

  private func sourceURL(_ id: String, _ state: State) throws -> URL {
    if id == automaticID, let root = try automaticRoot() { return root }
    guard let source = state.sources.first(where: { $0.id == id }) else {
      throw CatalogError.video_location_unavailable
    }
    return try resolve(source)
  }

  private func permitsEntry(_ path: String, source: String, state: State) -> Bool {
    #if os(macOS)
    if let registered = state.sources.first(where: { $0.id == source }),
       registered.bookmark == nil {
      return managedLegacyURL(path) != nil
    }
    #endif
    return true
  }

  private func list(_ arguments: [String: String]) throws -> [[String: Any]] {
    var state = try load()
    let words = (arguments["query"] ?? "").lowercased().split(whereSeparator: \.isWhitespace)
    let mode = words.isEmpty ? AETHER_VIDEO_LIST : AETHER_VIDEO_SEARCH
    let relative = arguments["relative"] ?? ""
    var entries: [(String, Entry)] = []
    if let id = arguments["source"] {
      entries = try catalog(sourceURL(id, state), relative, mode).map { (id, $0) }
    } else {
      if let root = try automaticRoot() {
        entries = try catalog(root, "", mode).map { (automaticID, $0) }
      }
      for source in state.sources {
        guard let root = try? resolve(source),
              let entry = try? catalog(root, "", AETHER_VIDEO_INSPECT).first else { continue }
        entries.append((source.id, entry))
        if !words.isEmpty, entry.isDirectory, let descendants = try? catalog(root, "", mode) {
          entries.append(contentsOf: descendants.filter { !$0.isDirectory }.map { (source.id, $0) })
        }
      }
    }
    var seen = Set<String>()
    var hiddenChanged = false
    let visible = entries.filter { source, entry in
      guard permitsEntry(entry.path, source: source, state: state) else { return false }
      if let previous = state.hidden[entry.path], let modified = entry.modified {
        if previous == modified { return false }
        state.hidden.removeValue(forKey: entry.path)
        hiddenChanged = true
      }
      let name = entry.fileName.lowercased()
      return words.allSatisfy { name.contains($0) } && seen.insert(entry.path).inserted
    }
    if hiddenChanged { try save(state) }
    return visible.sorted { lhs, rhs in
      if lhs.1.isDirectory != rhs.1.isDirectory { return lhs.1.isDirectory }
      let ordered = lhs.1.name.localizedStandardCompare(rhs.1.name)
      if ordered != .orderedSame { return ordered == .orderedAscending }
      return lhs.1.path.localizedStandardCompare(rhs.1.path) == .orderedAscending
    }.map { id, entry in
      entry.payload(source: id, removable: !entry.isDirectory || (id != automaticID && entry.relative.isEmpty))
    }
  }

  private func remove(_ arguments: [String: String]) throws {
    guard let id = arguments["source"], let relative = arguments["relative"] else {
      throw CatalogError.video_location_unavailable
    }
    var state = try load()
    guard let entry = try catalog(sourceURL(id, state), relative, AETHER_VIDEO_INSPECT).first,
          permitsEntry(entry.path, source: id, state: state) else {
      throw CatalogError.video_location_unavailable
    }
    if relative.isEmpty {
      state.sources.removeAll { $0.id == id }
      if let key = GodotMediaLibraryState.absolutePath(entry.path) {
        state.migratedRoots = (state.migratedRoots ?? []).union([key])
      }
    }
    if let modified = entry.modified {
      state.hidden[entry.path] = modified
      if let key = GodotMediaLibraryState.absolutePath(entry.path) {
        state.handledLegacyHidden = (state.handledLegacyHidden ?? []).union([key])
      }
    }
    try save(state)
    if !entry.isDirectory { playback?.forgetProgress(entry.path) }
  }

  private func playableLocation(
    _ arguments: [String: String]
  ) throws -> (path: String, root: URL, legacyPosition: Int64?) {
    guard let id = arguments["source"], let relative = arguments["relative"] else {
      throw CatalogError.video_location_unavailable
    }
    let state = try load()
    let root = try sourceURL(id, state)
    guard let entry = try catalog(root, relative, AETHER_VIDEO_INSPECT).first,
          permitsEntry(entry.path, source: id, state: state),
          !entry.isDirectory, state.hidden[entry.path] != entry.modified else {
      throw CatalogError.video_location_unavailable
    }
    if kind == .flash { return (entry.path, root, nil) }
    let automatic = try automaticRoot()
    let key = GodotMediaLibraryState.absolutePath(entry.path)
    let legacyPosition = key.flatMap { path in
      legacyRecords(state).lazy.compactMap { self.legacyValues($0.progress, automatic: automatic)[path] }.first
    }
    return (entry.path, root, legacyPosition)
  }

  private func add(_ url: URL) throws {
    var state = try load()
    guard let entry = try catalog(url, "", AETHER_VIDEO_INSPECT).first else {
      throw kind == .video ? CatalogError.unsupported_video : CatalogError.unsupported_flash
    }
    #if os(iOS)
    let options: URL.BookmarkCreationOptions = [.minimalBookmark]
    #else
    let options: URL.BookmarkCreationOptions = kind == .flash
      ? [.withSecurityScope] : [.withSecurityScope, .securityScopeAllowOnlyReadAccess]
    #endif
    let bookmark = try withAccess(url) { try url.bookmarkData(options: options) }
    let id = state.sources.first { $0.path == entry.path }?.id ?? UUID().uuidString
    state.sources.removeAll { $0.id == id }
    state.sources.append(Source(id: id, path: entry.path, bookmark: bookmark))
    let prefix = entry.path.hasSuffix("/") ? entry.path : entry.path + "/"
    let restored = state.hidden.keys.filter { path in
      path == entry.path || (entry.isDirectory && path.hasPrefix(prefix))
    }
    let keys = restored.compactMap(GodotMediaLibraryState.absolutePath)
    if !keys.isEmpty { state.handledLegacyHidden = (state.handledLegacyHidden ?? []).union(keys) }
    for path in restored { state.hidden.removeValue(forKey: path) }
    try save(state)
  }

  private func finishImport(_ url: URL?) {
    guard let (result, action) = pendingImport else { return }
    pendingImport = nil
    guard let url else {
      result(false)
      return
    }
    perform(result) {
      switch action {
      case .file, .folder:
        try self.add(url)
      case .legacyFolder, .legacyBackup:
        try self.importLegacy(url, backupFile: action == .legacyBackup)
      }
      return true
    }
  }

  private func importLegacy(_ url: URL, backupFile: Bool) throws {
    let isFlash = kind == .flash
    guard let backup = withAccess(url, {
      if backupFile { return GodotMediaLibraryState.readBackup(from: url) }
      guard let records = GodotMediaLibraryState.read(from: url, flash: isFlash) else { return nil }
      return isFlash ? GodotMediaLibraryBackup(flash: records) : GodotMediaLibraryBackup(video: records)
    }) else {
      throw CatalogError.legacy_media_unavailable
    }
    try Self.saveBackup(backup)
    _ = try load()
  }

  private func pick(_ action: ImportAction, result: @escaping FlutterResult) {
    guard pendingImport == nil else {
      result(Self.flutterError(CatalogError.video_library_unavailable))
      return
    }
    #if os(iOS)
    guard let host = presenter?() else {
      result(Self.flutterError(CatalogError.video_library_unavailable))
      return
    }
    pendingImport = (result, action)
    let type: UTType = action.picksFolder ? .folder : (action == .legacyBackup ? .json : .data)
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [type], asCopy: false)
    picker.delegate = self
    picker.presentationController?.delegate = self
    host.present(picker, animated: true)
    #else
    guard let window else {
      result(Self.flutterError(CatalogError.video_library_unavailable))
      return
    }
    pendingImport = (result, action)
    let panel = NSOpenPanel()
    panel.canChooseDirectories = action.picksFolder
    panel.canChooseFiles = !action.picksFolder
    if action == .legacyBackup { panel.allowedContentTypes = [.json] }
    panel.beginSheetModal(for: window) { response in
      self.finishImport(response == .OK ? panel.url : nil)
    }
    #endif
  }
}

#if os(iOS)
extension MediaLibraryPlugin: UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishImport(urls.first)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishImport(nil)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finishImport(nil)
  }
}
#endif
