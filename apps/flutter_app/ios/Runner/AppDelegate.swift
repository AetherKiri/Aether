import Flutter
import PhotosUI
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate,
    UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate, PHPickerViewControllerDelegate {
  private let inspections = DispatchQueue(label: "org.github.krkr2.flutter.import")
  private let covers = DispatchQueue(label: "org.github.krkr2.flutter.cover")
  private let shellStorage = DispatchQueue(label: "org.github.krkr2.flutter.shell", qos: .utility)
  private var pendingSelection: FlutterResult?
  private var coverPhoto: (picker: PHPickerViewController, game: [String: String], reply: FlutterResult)?
  private var pendingPathOnly = false
  private var pendingSaveExport = false
  private var pickerDirectoryScope: URL?
  // Main owns the pointer. The inspection queue borrows it until completion.
  private var archiveJob: OpaquePointer?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registrar = engineBridge.applicationRegistrar
    registrar.register(TyranoPlayback(messenger: registrar.messenger(), resolveLocation: Self.gameLocation),
                       withId: TyranoPlayback.channelName)
    registrar.register(RenpyPlayback(messenger: registrar.messenger(), resolveLocation: Self.gameLocation),
                       withId: RenpyPlayback.channelName)
    for kind in MediaLibraryPlugin.Kind.allCases {
      let library = MediaLibraryPlugin(kind: kind, registry: registrar.textures())
      library.presenter = { [weak self] in self?.filePresenter() }
      library.register(registrar.messenger())
    }
    let channel = FlutterMethodChannel(
      name: "aether/runtime_player",
      binaryMessenger: registrar.messenger()
    )
    let saveSync = FlutterMethodChannel(name: "aether/save_sync", binaryMessenger: registrar.messenger())
    let playback = RuntimePlayback(channel: channel, saveSyncChannel: saveSync, registry: registrar.textures())
    saveSync.setMethodCallHandler { call, result in
      guard call.method == "enabled" || call.method == "setEnabled" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let values = call.arguments as? [String: Any] else {
        result(Self.saveError("save_sync_unavailable"))
        return
      }
      let flag = values["enabled"] as? Bool
      guard call.method == "enabled" || flag != nil else {
        result(Self.saveError("save_sync_unavailable"))
        return
      }
      let location = values.compactMapValues { $0 as? String }
      playback.automaticSaveSync(resolveLocation: { try Self.gameLocation(location) }, runtime: location["runtime"],
                                 enabled: call.method == "setEnabled" ? flag : nil, result: result)
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(code: "host_unavailable", message: nil, details: nil))
        return
      }
      switch call.method {
      case "appVersion":
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        result(version.isEmpty ? nil : (build.isEmpty ? version : "\(version) (\(build))"))
      case "loadShell", "saveShell":
        let state = call.arguments as? String
        guard call.method == "loadShell" || state != nil else {
          result(FlutterError(code: "invalid_settings", message: nil, details: nil))
          return
        }
        self.shellStorage.async { Self.accessShell(state, result: result) }
      case "chooseFolder":
        self.chooseLocation([.folder], result: result)
      case "exportDiagnostics":
        guard let report = call.arguments as? String, !report.isEmpty,
              report.utf8.count <= 256 * 1024 else {
          result(FlutterError(code: "invalid_diagnostics", message: nil, details: nil))
          return
        }
        self.exportDiagnostics(report, result: result)
      case "openExternalUrl":
        guard let value = call.arguments as? String, let url = URL(string: value),
              url.scheme == "https", let host = url.host, !host.isEmpty else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { result($0) }
      case "chooseArchive":
        self.chooseLocation([.data], result: result)
      case "chooseSaveArchive":
        self.chooseLocation([.zip], result: result)
      case "cacheUsage", "clearRuntimeCache":
        let clear = call.method == "clearRuntimeCache"
        playback.performWhileIdle({ Self.manageRuntimeCache(clear: clear) },
                                  busyCode: "cache_busy", result: result)
      case "gameCacheUsage", "clearGameCache":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.saveError("cache_file_access"))
          return
        }
        let clear = call.method == "clearGameCache"
        playback.performWhileIdle({ Self.manageGameCache(arguments, clear: clear) },
                                  busyCode: "cache_busy", result: result)
      case "createSaveArchive", "restoreSaveArchive":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.saveError("save_location_unavailable"))
          return
        }
        let restore = call.method == "restoreSaveArchive"
        playback.performWhileIdle({ Self.exchangeSaves(arguments, restore: restore) },
                                  busyCode: "save_busy", result: result)
      case "presentSaveArchive":
        guard let arguments = call.arguments as? [String: Any],
              let identifier = arguments["archiveId"] as? String else {
          result(Self.saveError("save_file_access"))
          return
        }
        self.presentSaveArchive(identifier, previous: arguments["previous"] as? Bool == true,
                                result: result)
      case "discardSaveExport":
        if let identifier = call.arguments as? String,
           let url = Self.saveArchiveURL(identifier, previous: false) {
          try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        result(nil)
      case "uploadSaveArchiveToICloud", "downloadSaveArchiveFromICloud":
        guard let arguments = call.arguments as? [String: String], let title = arguments["title"] else {
          result(Self.saveError("cloud_transfer_failed"))
          return
        }
        self.cloudSaveArchive(upload: call.method == "uploadSaveArchiveToICloud",
                              title: title, identifier: arguments["archiveId"], result: result)
      case "chooseLaunchFile":
        guard let arguments = call.arguments as? [String: String],
              let directory = try? Self.location(arguments) else {
          result(Self.importError(nil))
          return
        }
        let types = ["exe", "xp3", "hcb"].compactMap { UTType(filenameExtension: $0) }
        self.chooseLocation(types, directory: directory, pathOnly: true, result: result)
      case "chooseCover":
        let arguments = call.arguments as? [String: String] ?? [:]
        let directory = try? Self.location(arguments)
        self.chooseLocation([.png, .jpeg, .webP], directory: directory, result: result)
      case "chooseGameFont":
        let arguments = call.arguments as? [String: String] ?? [:]
        let directory = try? Self.location(arguments)
        let types = ["ttf", "otf"].compactMap { UTType(filenameExtension: $0) }
        self.chooseLocation(types, directory: directory, result: result)
      case "gameTextSettings", "setGameEncoding", "importGameFont", "resetGameFont", "gameFontPreview":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.saveError("text_file_access"))
          return
        }
        let method = call.method
        self.covers.async {
          let answer = Self.processGameText(arguments, method: method)
          DispatchQueue.main.async { result(answer) }
        }
      case "chooseCoverPhoto":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.saveError("cover_file_error"))
          return
        }
        self.chooseCoverPhoto(arguments, result: result)
      case "saveCoverImage":
        guard let arguments = call.arguments as? [String: Any],
              let data = arguments["imageData"] as? FlutterStandardTypedData,
              let id = arguments["vndbId"] as? String else {
          result(Self.saveError("invalid_cover_image"))
          return
        }
        let game = arguments.compactMapValues { $0 as? String }
        self.covers.async {
          let answer = Self.storeCoverImage(game, data: data.data, source: "vndb", id: id)
          DispatchQueue.main.async { result(answer) }
        }
      case "coverPreview", "saveCover", "clearCover":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.importError(nil))
          return
        }
        let method = call.method
        self.covers.async {
          let answer = Self.processCover(arguments, method: method)
          DispatchQueue.main.async { result(answer) }
        }
      case "launchFileOptions", "validateLaunchFile":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.importError(nil))
          return
        }
        let validate = call.method == "validateLaunchFile"
        self.inspections.async {
          let answer = Self.withLocation(arguments) { root in
            root.withUnsafeFileSystemRepresentation { path in
              if !validate { return Self.decodeJSON(aether_ios_launch_file_options(path)) }
              if let suggestion = arguments["suggestion"] {
                return root.appendingPathComponent(suggestion).withUnsafeFileSystemRepresentation {
                  Self.decodeJSON(aether_ios_validate_launch_file(path, $0))
                }
              }
              guard let selected = arguments["selectedPath"] else { return nil }
              return URL(fileURLWithPath: selected).withUnsafeFileSystemRepresentation {
                Self.decodeJSON(aether_ios_validate_launch_file(path, $0))
              }
            }
          }
          DispatchQueue.main.async { result(answer) }
        }
      case "nativeSessions":
        result(RuntimePlayback.providers())
      case "inspect":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.importError(nil))
          return
        }
        self.inspections.async {
          let details = Self.inspect(arguments)
          DispatchQueue.main.async { result(details) }
        }
      case "inspectArchive", "extractArchive":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.importError(nil))
          return
        }
        self.processArchive(arguments, extract: call.method == "extractArchive", result: result)
      case "archiveProgress":
        result(aether_archive_job_progress(self.archiveJob))
      case "cancelArchive":
        aether_archive_job_cancel(self.archiveJob)
        result(nil)
      case "open":
        guard let arguments = call.arguments as? [String: String] else {
          result(Self.importError(nil))
          return
        }
        playback.open(resolveLocation: { try Self.gameLocation(arguments) },
                      selectedFile: arguments["launchFile"], runtime: arguments["runtime"],
                      storage: Self.appStorage(), result: result)
      case "setPaused":
        playback.setPaused(call.arguments as? Bool == true, result: result)
      case "input":
        if let input = call.arguments as? [String: NSNumber] { playback.input(input) }
        result(nil)
      case "close":
        playback.close(result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func accessShell(_ state: String?, result: @escaping FlutterResult) {
    let answer: Any?
    do {
      let directory = try FileManager.default.url(for: .applicationSupportDirectory,
                                                   in: .userDomainMask, appropriateFor: nil, create: true)
      let file = directory.appendingPathComponent("AstryxShell.json")
      if let state {
        try Data(state.utf8).write(to: file, options: .atomic)
        answer = nil
      } else {
        do {
          answer = try String(contentsOf: file, encoding: .utf8)
        } catch CocoaError.fileReadNoSuchFile {
          answer = UserDefaults.standard.string(forKey: "AstryxShell")
        }
      }
    } catch {
      answer = FlutterError(code: "shell_storage", message: error.localizedDescription, details: nil)
    }
    DispatchQueue.main.async { result(answer) }
  }

  private func filePresenter() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }?.keyWindow
    var presenter = window?.rootViewController
    while let modal = presenter?.presentedViewController { presenter = modal }
    return presenter
  }

  private func chooseLocation(_ types: [UTType], directory: URL? = nil,
                              pathOnly: Bool = false, result: @escaping FlutterResult) {
    guard pendingSelection == nil, coverPhoto == nil, let presenter = filePresenter() else {
      result(Self.importError(nil))
      return
    }
    pendingSelection = result
    pendingPathOnly = pathOnly
    if let directory, directory.startAccessingSecurityScopedResource() {
      pickerDirectoryScope = directory
    }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
    picker.delegate = self
    picker.directoryURL = directory
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else {
      finishSelection(nil)
      return
    }
    if pendingSaveExport {
      finishSelection(true)
      return
    }
    if pendingPathOnly {
      finishSelection(url.path)
      return
    }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let bookmark = try url.bookmarkData(options: .minimalBookmark)
      finishSelection(["path": url.path, "bookmark": bookmark.base64EncodedString()])
    } catch {
      finishSelection(Self.importError(error))
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishSelection(nil)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if let selection = coverPhoto, presentationController.presentedViewController === selection.picker {
      coverPhoto = nil
      selection.reply(nil)
      return
    }
    finishSelection(nil)
  }

  private func chooseCoverPhoto(_ game: [String: String], result: @escaping FlutterResult) {
    guard pendingSelection == nil, coverPhoto == nil, let presenter = filePresenter() else {
      result(Self.saveError("cover_photo_unavailable"))
      return
    }
    var configuration = PHPickerConfiguration()
    configuration.filter = .images
    configuration.selectionLimit = 1
    configuration.preferredAssetRepresentationMode = .compatible
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    picker.modalPresentationStyle = .formSheet
    picker.presentationController?.delegate = self
    coverPhoto = (picker, game, result)
    presenter.present(picker, animated: true)
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    guard let selection = coverPhoto, selection.picker === picker else { return }
    coverPhoto = nil
    picker.dismiss(animated: true)
    guard let provider = results.first?.itemProvider else {
      selection.reply(nil)
      return
    }
    guard let type = provider.registeredTypeIdentifiers.first(where: {
      UTType($0)?.conforms(to: .image) == true
    }) else {
      selection.reply(Self.saveError("cover_photo_read"))
      return
    }
    let worker = covers
    _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, error in
      let data: Data
      do {
        guard let url, let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 64 * 1024 * 1024 else {
          DispatchQueue.main.async { selection.reply(Self.saveError("cover_photo_read", error)) }
          return
        }
        data = try Data(contentsOf: url)
      } catch {
        DispatchQueue.main.async { selection.reply(Self.saveError("cover_photo_read", error)) }
        return
      }
      worker.async {
        let failure = Self.storeCoverImage(selection.game, data: data, source: "photos")
        DispatchQueue.main.async { selection.reply(failure ?? true) }
      }
    }
  }

  private func finishSelection(_ value: Any?) {
    let result = pendingSelection
    pendingSelection = nil
    pendingPathOnly = false
    pendingSaveExport = false
    pickerDirectoryScope?.stopAccessingSecurityScopedResource()
    pickerDirectoryScope = nil
    result?(value)
  }

  private func presentSaveArchive(_ identifier: String, previous: Bool,
                                  result: @escaping FlutterResult) {
    guard let archive = Self.saveArchiveURL(identifier, previous: previous),
          FileManager.default.fileExists(atPath: archive.path) else {
      result(Self.saveError("save_file_access"))
      return
    }
    presentFileExport(archive, result: result)
  }

  private func presentFileExport(_ file: URL, result: @escaping FlutterResult) {
    guard pendingSelection == nil, coverPhoto == nil, let presenter = filePresenter() else {
      result(Self.saveError("export_busy"))
      return
    }
    pendingSelection = result
    pendingSaveExport = true
    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    picker.delegate = self
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  private func exportDiagnostics(_ report: String, result: @escaping FlutterResult) {
    let worker = shellStorage
    worker.async {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      let file = directory.appendingPathComponent("Aether-Diagnostics.json")
      do {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try report.write(to: file, atomically: true, encoding: .utf8)
      } catch {
        try? FileManager.default.removeItem(at: directory)
        DispatchQueue.main.async { result(Self.saveError("write_failed", error)) }
        return
      }
      DispatchQueue.main.async {
        self.presentFileExport(file) { reply in
          worker.async { try? FileManager.default.removeItem(at: directory) }
          result(reply)
        }
      }
    }
  }

  private func cloudSaveArchive(upload: Bool, title: String, identifier: String?,
                                result: @escaping FlutterResult) {
    let id = upload ? identifier : UUID().uuidString
    let files = FileManager.default
    guard pendingSelection == nil, let id, let archive = Self.saveArchiveURL(id, previous: false),
          !upload || files.fileExists(atPath: archive.path) else {
      result(Self.saveError("save_file_access"))
      return
    }

    if !upload {
      do {
        try files.createDirectory(at: archive.deletingLastPathComponent(), withIntermediateDirectories: true)
      } catch {
        result(Self.saveError("write_failed", error))
        return
      }
    }
    let pickerTitle = Self.localized("Choose an iCloud Drive saves folder", "选择 iCloud Drive 存档文件夹")
    let started = beginCloudSaveTransfer(upload: upload, path: archive.path,
                                        gameTitle: title, pickerTitle: pickerTitle) { status, detail in
      switch status {
      case "uploaded": result(true)
      case "downloaded": result(["archiveId": id, "archivePath": archive.path])
      default:
        if !upload { try? files.removeItem(at: archive.deletingLastPathComponent()) }
        if status == "cancelled" { result(nil); return }
        let code = status == "error" ? "cloud_transfer_failed" : status
        result(FlutterError(code: code, message: detail.isEmpty ? nil : detail, details: nil))
      }
    }
    if !started {
      if !upload { try? files.removeItem(at: archive.deletingLastPathComponent()) }
      result(Self.saveError("save_busy"))
    }
  }

  nonisolated private static func saveArchiveURL(_ identifier: String, previous: Bool) -> URL? {
    guard let id = UUID(uuidString: identifier) else { return nil }
    let files = FileManager.default
    let parent = previous
      ? files.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Save Backups")
      : files.temporaryDirectory.appendingPathComponent("Aether Save Exports")
    return parent.appendingPathComponent(id.uuidString).appendingPathComponent("Aether Saves.zip")
  }

  nonisolated private static func exchangeSaves(_ arguments: [String: String], restore: Bool) -> Any {
    guard let title = arguments["title"], let runtime = arguments["runtime"] else {
      return saveError("save_location_unavailable")
    }
    let game: URL
    do {
      guard let location = try gameLocation(arguments) else { return saveError("save_location_unavailable") }
      game = location
    } catch CocoaError.fileReadNoSuchFile {
      return saveError("game_directory_missing")
    } catch {
      return saveError("save_location_unavailable", error)
    }
    let identifier = UUID().uuidString
    guard let output = saveArchiveURL(identifier, previous: restore) else { return saveError("write_failed") }
    let user = appStorage()
    let gameAccess = game.startAccessingSecurityScopedResource()
    defer { if gameAccess { game.stopAccessingSecurityScopedResource() } }
    let coordinator = NSFileCoordinator()
    var accessError: NSError?
    var report: [String: Any]?
    func exchange(_ root: URL, _ archive: URL) {
      let result = aether_save_exchange(root.path, user.path, title, runtime, arguments["launchFile"] ?? "",
                                        archive.path, restore ? output.path : nil)
      if let result {
        defer { aether_save_exchange_free(result) }
        let data = Data(bytes: result, count: strlen(result))
        report = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      }
    }
    if restore {
      var selected = ["path": arguments["archivePath"] ?? ""]
      selected["bookmark"] = arguments["archiveBookmark"]
      guard let archive = try? location(selected) else { return saveError("save_file_access") }
      let archiveAccess = archive.startAccessingSecurityScopedResource()
      defer { if archiveAccess { archive.stopAccessingSecurityScopedResource() } }
      coordinator.coordinate(readingItemAt: archive, options: [], writingItemAt: game,
                             options: [], error: &accessError) { source, target in
        exchange(target, source)
      }
    } else {
      coordinator.coordinate(readingItemAt: game, options: [], error: &accessError) { source in
        exchange(source, output)
      }
    }
    let previous = restore && report?["backedUp"] as? Bool == true
    guard var result = report, let error = result["error"] as? String, error.isEmpty else {
      if !previous { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
      return saveError((report?["error"] as? String) ?? "save_file_access", accessError,
                       previous: previous ? identifier : nil)
    }
    if !restore || previous {
      result["archiveId"] = identifier
      result["archivePath"] = output.path
    }
    return result
  }

  nonisolated private static func saveError(_ code: String, _ error: Error? = nil,
                                             previous: String? = nil) -> FlutterError {
    FlutterError(code: code, message: error?.localizedDescription,
                 details: previous.map { ["archiveId": $0] })
  }

  nonisolated private static func inspect(_ arguments: [String: String]) -> Any {
    withLocation(arguments) { readable in
      readable.withUnsafeFileSystemRepresentation { location in
        Self.decodeJSON(aether_ios_inspect_game(location))
      }
    }
  }

  nonisolated private static func decodeJSON(_ result: UnsafeMutablePointer<CChar>?) -> Any? {
    guard let result else { return nil }
    defer { aether_ios_free_import(result) }
    let data = Data(bytes: result, count: strlen(result))
    return try? JSONSerialization.jsonObject(with: data)
  }

  nonisolated private static func coverData(
      _ read: (UnsafeMutablePointer<Int>) -> UnsafeMutablePointer<CChar>?) -> Data? {
    var length = 0
    guard let image = read(&length) else { return nil }
    defer { aether_ios_free_import(image) }
    return Data(bytes: image, count: length)
  }

  nonisolated private static func processCover(_ arguments: [String: String], method: String) -> Any? {
    if method == "coverPreview" {
      let value = withLocation(arguments) { root in
        root.withUnsafeFileSystemRepresentation { path in
          coverData { aether_ios_cover_preview(path, arguments["small"] == "1" ? 1 : 0, $0) } ?? Data()
        }
      }
      if let preview = value as? Data {
        return preview.isEmpty ? nil : FlutterStandardTypedData(bytes: preview)
      }
      return value
    }
    var png: Data?
    if method == "saveCover" {
      var source = ["path": arguments["sourcePath"] ?? ""]
      source["bookmark"] = arguments["sourceBookmark"]
      png = withLocation(source) { url in
        url.withUnsafeFileSystemRepresentation { path in
          coverData { aether_ios_read_cover_image(path, $0) }
        }
      } as? Data
      if png == nil {
        return FlutterError(code: "invalid_cover_image", message: nil, details: nil)
      }
    }
    let value = withLocation(arguments, writing: true) { root in
      root.withUnsafeFileSystemRepresentation { path in
        if let png {
          return png.withUnsafeBytes { bytes in
            String(cString: aether_ios_save_cover(path, bytes.baseAddress, bytes.count))
          }
        }
        return String(cString: aether_ios_clear_cover(path))
      }
    }
    return coverWriteResult(value)
  }

  nonisolated private static func storeCoverImage(_ game: [String: String], data: Data,
                                                  source: String, id: String = "") -> Any? {
    let value = withLocation(game, writing: true) { root in
      root.withUnsafeFileSystemRepresentation { path in
        data.withUnsafeBytes { bytes in
          String(cString: aether_ios_save_cover_image(path, bytes.baseAddress, bytes.count, source, id))
        }
      }
    }
    return coverWriteResult(value)
  }

  nonisolated private static func coverWriteResult(_ value: Any?) -> Any? {
    if let error = value as? String {
      return error.isEmpty ? nil : Self.saveError(error)
    }
    return value
  }

  nonisolated private static func processGameText(_ game: [String: String], method: String) -> Any {
    func update(_ source: URL?) -> Any {
      withLocation(game, writing: method != "gameTextSettings" && method != "gameFontPreview") { root in
        let value = source?.path ?? game["encoding"] ?? ""
        guard let reply = decodeJSON(aether_ios_game_text(root.path, method, value)) as? [String: Any] else {
          return saveError("text_file_access")
        }
        if let code = reply["error"] as? String { return saveError(code) }
        if method == "gameFontPreview" {
          guard let path = reply["path"] as? String,
                let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
                !data.isEmpty, data.count <= 32 * 1024 * 1024
          else { return saveError("text_font_missing") }
          return FlutterStandardTypedData(bytes: data)
        }
        return reply
      }
    }
    if method == "importGameFont" {
      var source = ["path": game["sourcePath"] ?? ""]
      source["bookmark"] = game["sourceBookmark"]
      return withLocation(source) { update($0) }
    }
    return update(nil)
  }

  private func processArchive(_ arguments: [String: String], extract: Bool,
                              result: @escaping FlutterResult) {
    guard archiveJob == nil, let job = aether_archive_job_create() else {
      result(FlutterError(code: "archive_busy", message: nil, details: nil))
      return
    }
    archiveJob = job
    inspections.async {
      let details = Self.withLocation(arguments) { readable in
        readable.withUnsafeFileSystemRepresentation { location in
          let password = arguments["password"] ?? ""
          let json: UnsafeMutablePointer<CChar>?
          if extract {
            json = aether_archive_job_extract(job, location, Self.managedLibrary.path, password)
          } else {
            json = aether_archive_job_inspect(job, location, password)
          }
          guard let json else { return nil }
          defer { aether_archive_free_result(json) }
          let data = Data(bytes: json, count: strlen(json))
          guard var reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
          else { return nil }
          if let path = reply["gamePath"] as? String, !path.isEmpty,
             let bookmark = try? URL(fileURLWithPath: path).bookmarkData(options: .minimalBookmark) {
            reply["bookmark"] = bookmark.base64EncodedString()
          }
          return reply
        }
      }
      DispatchQueue.main.async {
        self.archiveJob = nil
        aether_archive_job_destroy(job)
        result(details)
      }
    }
  }

  nonisolated private static func withLocation(
      _ arguments: [String: String], writing: Bool = false, operation: (URL) -> Any?) -> Any {
    do {
      guard let url = try location(arguments) else { return importError(nil) }
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      var details: Any?
      var accessError: NSError?
      let coordinator = NSFileCoordinator()
      if writing {
        coordinator.coordinate(writingItemAt: url, options: [], error: &accessError) { writable in
          details = operation(writable)
        }
      } else {
        coordinator.coordinate(readingItemAt: url, options: [], error: &accessError) { readable in
          details = operation(readable)
        }
      }
      if let details { return details }
      return importError(accessError)
    } catch {
      return importError(error)
    }
  }

  nonisolated private static func location(_ arguments: [String: String]) throws -> URL? {
    guard let path = arguments["path"], !path.isEmpty else { return nil }
    let stored = URL(fileURLWithPath: path)
    if let managed = managedGameLocation(stored) { return managed }
    guard let encoded = arguments["bookmark"] else { return stored }
    guard let data = Data(base64Encoded: encoded) else { return nil }
    var stale = false
    return try URL(resolvingBookmarkData: data, options: .withoutUI,
                   relativeTo: nil, bookmarkDataIsStale: &stale)
  }

  nonisolated private static func gameLocation(_ arguments: [String: String]) throws -> URL? {
    if let path = arguments["path"], !path.isEmpty,
       let managed = managedGameLocation(URL(fileURLWithPath: path)) {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: managed.path, isDirectory: &isDirectory),
            isDirectory.boolValue else { throw CocoaError(.fileReadNoSuchFile) }
      return managed
    }
    return try location(arguments)
  }

  // The device's application-container UUID can change across installations.
  // Only rebase the app-owned Documents/Games layout. Other locations keep
  // using their original security-scoped bookmarks.
  nonisolated private static func managedGameLocation(_ stored: URL) -> URL? {
    var path = stored.standardizedFileURL.path
    if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
    let components = path.split(separator: "/").map(String.init)
    let sandbox = ["var", "mobile", "Containers", "Data", "Application"]
    guard components.count >= 9, Array(components.prefix(5)) == sandbox,
          UUID(uuidString: components[5]) != nil,
          components[6] == "Documents", components[7] == "Games",
          let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    return components.dropFirst(7).reduce(documents) { $0.appendingPathComponent($1) }
  }

  nonisolated private static func appStorage() -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Aether ONS Preview", isDirectory: true)
  }

  nonisolated static var managedLibrary: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Games", isDirectory: true)
  }

  nonisolated private static func manageRuntimeCache(clear: Bool) -> Any {
    var bytes: Int64 = 0
    let path = appStorage().path
    let success = clear ? aether_runtime_cache_clear(path) : aether_runtime_cache_measure(path, &bytes)
    if success { return bytes }
    return FlutterError(code: "cache_file_access", message: nil, details: nil)
  }

  nonisolated private static func manageGameCache(_ arguments: [String: String], clear: Bool) -> Any {
    do {
      guard let game = try location(arguments) else { return saveError("cache_file_access") }
      let scoped = game.startAccessingSecurityScopedResource()
      defer { if scoped { game.stopAccessingSecurityScopedResource() } }
      var bytes: Int64 = 0
      let storage = appStorage().path
      let library = managedLibrary.path
      let success = clear
        ? aether_runtime_cache_clear_game(storage, game.path, library)
        : aether_runtime_cache_measure_game(storage, game.path, library, &bytes)
      if success { return bytes }
      return saveError("cache_file_access")
    } catch {
      return saveError("cache_file_access", error)
    }
  }

  nonisolated private static func importError(_ error: Error?) -> FlutterError {
    FlutterError(code: "game_import_failed",
                 message: error?.localizedDescription ?? localized(
                   "Choose a readable game folder or archive.", "请选择可以读取的游戏目录或压缩包。"),
                 details: nil)
  }

  nonisolated private static func localized(_ en: String, _ zh: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
  }
}
