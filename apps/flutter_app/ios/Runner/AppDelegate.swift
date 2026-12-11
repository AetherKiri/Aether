import Flutter
import UIKit
import UniformTypeIdentifiers

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate,
    UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private let inspections = DispatchQueue(label: "org.github.krkr2.flutter.import")
  private let covers = DispatchQueue(label: "org.github.krkr2.flutter.cover")
  private var pendingSelection: FlutterResult?
  private var pendingPathOnly = false
  private var pickerDirectoryScope: URL?
  // Main owns the pointer. The inspection queue borrows it until completion.
  private var archiveJob: OpaquePointer?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "aether/runtime_player",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else {
        result(FlutterError(code: "host_unavailable", message: nil, details: nil))
        return
      }
      let defaults = UserDefaults.standard
      let key = "AstryxShell"
      switch call.method {
      case "loadShell":
        result(defaults.string(forKey: key))
      case "saveShell":
        if let state = call.arguments as? String {
          defaults.set(state, forKey: key)
          result(nil)
        } else {
          result(FlutterError(code: "invalid_settings", message: nil, details: nil))
        }
      case "openExternalUrl":
        guard let value = call.arguments as? String, let url = URL(string: value),
              url.scheme == "https", let host = url.host, !host.isEmpty else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { result($0) }
      case "chooseFolder":
        self.chooseLocation([.folder], result: result)
      case "chooseArchive":
        self.chooseLocation([.data], result: result)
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
        result([String]())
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
        result(FlutterError(
          code: "native_session_unavailable",
          message: Self.localized(
            "The iOS preview can import this game. Playback is coming in a later build.",
            "此 iOS 预览可导入游戏，播放将随运行时接入。"),
          details: nil))
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func chooseLocation(_ types: [UTType], directory: URL? = nil,
                              pathOnly: Bool = false, result: @escaping FlutterResult) {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }?.keyWindow
    guard pendingSelection == nil, let root = window?.rootViewController else {
      result(Self.importError(nil))
      return
    }
    var presenter = root
    while let modal = presenter.presentedViewController {
      presenter = modal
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
    finishSelection(nil)
  }

  private func finishSelection(_ value: Any?) {
    let result = pendingSelection
    pendingSelection = nil
    pendingPathOnly = false
    pickerDirectoryScope?.stopAccessingSecurityScopedResource()
    pickerDirectoryScope = nil
    result?(value)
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
    if let error = value as? String {
      return error.isEmpty ? nil : FlutterError(code: error, message: nil, details: nil)
    }
    return value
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
            let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let library = documents.appendingPathComponent("Games", isDirectory: true)
            json = aether_archive_job_extract(job, location, library.path, password)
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
    guard let encoded = arguments["bookmark"] else { return URL(fileURLWithPath: path) }
    guard let data = Data(base64Encoded: encoded) else { return nil }
    var stale = false
    return try URL(resolvingBookmarkData: data, options: .withoutUI,
                   relativeTo: nil, bookmarkDataIsStale: &stale)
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
