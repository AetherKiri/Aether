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
  private let gameImportSceneDelegate = FilesGameImportSceneDelegate()
  private enum SelectionKind { case location, pathOnly, saveExport, legacyGameCards }
  private var pendingSelection: FlutterResult?
  private var pendingSelectionKind: SelectionKind = .location
  private weak var selectionPicker: UIDocumentPickerViewController?
  private var coverPhoto: (picker: PHPickerViewController, game: [String: String], reply: FlutterResult)?
  private var runtimeFileDialog: RuntimeFileDialog?
  private var nextRuntimeFile: (fields: [String: String], reply: (URL?, URL?) -> Void)?
  private var pickerDirectoryScope: URL?
  // Main owns the pointer. The inspection queue borrows it until completion.
  private var archiveJob: OpaquePointer?

  struct GameLocation: Sendable {
    let scopeURL: URL
    let directFile: String?

    init(scopeURL: URL, directFile: String? = nil) {
      self.scopeURL = scopeURL
      self.directFile = directFile
    }

    // The caller must hold the directory's security scope while resolving and using the entry.
    nonisolated func item(in coordinatedURL: URL) -> URL? {
      guard let directFile else { return coordinatedURL }
      return coordinatedURL.withUnsafeFileSystemRepresentation { path in
        guard let selection = AppDelegate.decodeJSON(aether_game_cards_validate_entry_json(path, directFile),
                                                      free: aether_game_cards_free_json) as? [String: String],
              selection["reason"] == "", selection["launchFile"] == directFile else { return nil }
        return coordinatedURL.appendingPathComponent(directFile, isDirectory: false)
      }
    }

    nonisolated func priorRoot(_ path: String?) -> String? {
      guard directFile != nil, let path, !path.isEmpty else { return path }
      return URL(fileURLWithPath: path).deletingLastPathComponent().path
    }

    nonisolated func automaticSaveSyncGame(runtime: String, selectedFile: String?,
                                         inside managedLibrary: URL) -> AppleSaveSyncGame? {
      let selection = directFile == nil ? (selectedFile ?? "") : ""
      guard !runtime.utf8.contains(0), !selection.utf8.contains(0) else { return nil }
      let scoped = scopeURL.startAccessingSecurityScopedResource()
      defer { if scoped { scopeURL.stopAccessingSecurityScopedResource() } }
      var game: AppleSaveSyncGame?
      NSFileCoordinator().coordinate(readingItemAt: scopeURL, options: [], error: nil) { folder in
        guard let managed = AppleSaveSyncGame(folder, inside: managedLibrary),
              let item = item(in: folder) else { return }
        let dedicated = runtime == "tyranoscript" || runtime == "renpy"
        if directFile != nil {
          guard !dedicated, ["ain", "a"].contains(item.pathExtension.lowercased()),
                ["xsystem4", "xsystem35", "system3"].contains(runtime),
                let detected = AppDelegate.decodeJSON(aether_ios_inspect_game(item.path)) as? [String: Any],
                detected["runtime"] as? String == runtime else { return }
        }
        let reply = dedicated
          ? aether_save_sync_route_ios_dedicated_game(item.path, AppDelegate.appStorage().path, runtime)
          : aether_save_sync_route_ios_game(item.path, runtime, selection)
        guard let route = AppDelegate.decodeJSON(reply,
                                                  free: aether_save_exchange_free) as? [String: String],
              let path = route["path"], let name = route["game"], let bank = route["bank"] else { return }
        game = managed.routed(savePath: path, gameName: name, bank: bank)
      }
      return game
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let registrar = engineBridge.applicationRegistrar
    engineBridge.pluginRegistry.registrar(forPlugin: "AetherFilesGameImport")?.addSceneDelegate(gameImportSceneDelegate)
    let gameImport = FlutterMethodChannel(name: "aether/game_import", binaryMessenger: registrar.messenger())
    GameImportHost.flutter.observeFlutterEvents {
      DispatchQueue.main.async { gameImport.invokeMethod("gameImportAvailable", arguments: nil) }
    }
    gameImport.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(Self.importError(nil)); return }
      switch call.method {
      case "takeGameImportEvents":
        self.shellStorage.async {
          let response: Any
          do { response = try GameImportHost.flutter.takeFlutterEvents() }
          catch { response = Self.importError(error) }
          DispatchQueue.main.async { result(response) }
        }
      case "ackGameImportEvent":
        guard let path = call.arguments as? String else { result(Self.importError(nil)); return }
        self.shellStorage.async {
          let error: FlutterError?
          do {
            try GameImportHost.flutter.acknowledgeFlutterEvent(path: path)
            error = nil
          } catch let failure { error = Self.importError(failure) }
          DispatchQueue.main.async { result(error) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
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
    registrar.register(TyranoPlayback(messenger: registrar.messenger(), resolveLocation: Self.dedicatedGameLocation,
                                     makeSaveSession: playback.makeDedicatedSaveSession),
                       withId: TyranoPlayback.channelName)
    registrar.register(RenpyPlayback(messenger: registrar.messenger(), resolveLocation: Self.dedicatedGameLocation,
                                    makeSaveSession: playback.makeDedicatedSaveSession),
                       withId: RenpyPlayback.channelName)
    playback.chooseRuntimeFile = { [weak self] fields, completion in
      guard let self else { completion(nil, nil); return }
      self.chooseRuntimeDocument(fields, completion: completion)
    }
    playback.cancelRuntimeFile = { [weak self] in self?.cancelRuntimeDocument() }
    playback.runtimePresenter = { [weak self] in self?.filePresenter() }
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
                                 selectedFile: location["launchFile"], storage: Self.appStorage(),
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
      case "xsystemModsAvailable":
        guard let arguments = call.arguments as? [String: String], let runtime = arguments["runtime"] else {
          result(false)
          return
        }
        self.inspections.async {
          let available = Self.withLocation(arguments) { item in
            let root = arguments["directFile"] == nil ? item : item.deletingLastPathComponent()
            return aether_xsystem_mods_available(root.path, runtime)
          } as? Bool ?? false
          DispatchQueue.main.async { result(available) }
        }
      case "xsystemMods":
        guard let arguments = call.arguments as? [String: String],
              let operation = arguments["operation"], ["list", "uninstall"].contains(operation) else {
          result(Self.saveError("invalid_operation"))
          return
        }
        playback.performWhileIdle({
          Self.manageXsystemMods(arguments, operation: operation)
        }, busyCode: "mod_busy", result: result)
      case "installXsystemMod":
        guard let values = call.arguments as? [String: Any] else {
          result(Self.saveError("invalid_game"))
          return
        }
        let arguments = values.compactMapValues { $0 as? String }
        self.chooseLocation(values["folder"] as? Bool == true ? [.folder] : [.data]) { selection in
          guard let source = selection as? [String: String] else {
            result(selection)
            return
          }
          playback.performWhileIdle({
            Self.manageXsystemMods(arguments, operation: "install", source: source)
          }, busyCode: "mod_busy", result: result)
        }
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
      case "recoverLegacyMinoriSaves":
        guard let game = call.arguments as? [String: String], game["runtime"] == "minori" else {
          result(Self.saveError("unsafe_path"))
          return
        }
        self.chooseMinoriRecoveryFolder(game, playback: playback, result: result)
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
        self.chooseLocation(types, directory: directory, kind: .pathOnly, result: result)
      case "chooseCover":
        let arguments = call.arguments as? [String: String] ?? [:]
        let directory = try? Self.gameLocation(arguments, requireManagedDirectory: false)?.scopeURL
        self.chooseLocation([.png, .jpeg, .webP], directory: directory, result: result)
      case "chooseGameFont":
        let arguments = call.arguments as? [String: String] ?? [:]
        let directory = try? Self.gameLocation(arguments, requireManagedDirectory: false)?.scopeURL
        let types = ["ttf", "otf"].compactMap { UTType(filenameExtension: $0) }
        self.chooseLocation(types, directory: directory, result: result)
      case "chooseGameTextTransfer":
        self.chooseLocation([.json], result: result)
      case "readLegacyGameCards":
        self.chooseLocation([.json], kind: .legacyGameCards, result: result)
      case "gameTextSettings", "setGameEncoding", "importGameFont", "resetGameFont", "gameFontPreview",
           "importGameTextTransfer", "clearGameTextTransfer":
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
      case "gameRenderScaling", "gameRenderSettings":
        guard let arguments = call.arguments as? [String: String] else {
          result(nil)
          return
        }
        let scalingOnly = call.method == "gameRenderScaling"
        self.inspections.async {
          let answer = Self.withLocation(arguments) { root in
            if scalingOnly {
              guard let scaling = aether_game_render_scaling(root.path) else { return NSNull() }
              return String(cString: scaling)
            }
            return Self.decodeJSON(aether_game_render_read_settings_json(root.path),
                                   free: aether_game_render_free_json) ?? [String: Any]()
          }
          DispatchQueue.main.async { result(answer) }
        }
      case "frameEnhancementCapabilities":
        self.inspections.async {
          let answer = Self.jsonObject(aether_frame_output_apple_enhancement_capabilities_json())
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
              if let portable = arguments["portableEntry"] {
                guard !portable.utf8.contains(0) else {
                  return ["reason": "entry_outside_game", "launchFile": ""]
                }
                return Self.decodeJSON(aether_game_cards_validate_entry_json(path, portable),
                                       free: aether_game_cards_free_json)
              }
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
        self.processArchive(arguments, extract: call.method == "extractArchive", playback: playback, result: result)
      case "archiveProgress":
        result(aether_archive_job_progress(self.archiveJob))
      case "cancelArchive":
        aether_archive_job_cancel(self.archiveJob)
        result(nil)
      case "open":
        guard let values = call.arguments as? [String: Any] else {
          result(Self.importError(nil))
          return
        }
        let arguments = values.compactMapValues { $0 as? String }
        playback.open(resolveLocation: { try Self.gameLocation(arguments) },
                      selectedFile: arguments["launchFile"], runtime: arguments["runtime"],
                      startupScript: arguments["startupScript"], priorGamePath: arguments["path"], storage: Self.appStorage(),
                      pluginLoadMode: arguments["pluginLoadMode"],
                      rendering: RuntimePlayback.RenderPreferences(
                        scalingOverride: arguments["gameScalingOverride"],
                        defaultScaling: arguments["defaultGameScaling"],
                        resolutionOverride: arguments["gameOutputResolutionOverride"],
                        defaultResolution: arguments["defaultGameOutputResolution"],
                        frameEnhancement: Self.encodeRenderPreference(values["frameEnhancement"]),
                        appFrameEnhancement: Self.encodeRenderPreference(values["appFrameEnhancement"])),
                      result: result)
      case "setPaused":
        playback.setPaused(call.arguments as? Bool == true, result: result)
      case "setOutputViewport":
        func integer(_ value: Any?) -> Int64? {
          guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                "cCsSiIlLqQ".contains(String(cString: number.objCType)) else { return nil }
          return number as? Int64
        }
        guard let arguments = call.arguments as? [String: Any],
              let session = integer(arguments["session"]), session >= 0,
              let width = integer(arguments["width"]), width > 0, width <= Int64(Int32.max),
              let height = integer(arguments["height"]), height > 0, height <= Int64(Int32.max) else {
          result(false)
          return
        }
        playback.setOutputViewport(session: UInt64(session), width: UInt32(width), height: UInt32(height), result: result)
      case "runtimePlatformReady":
        playback.platformReady((call.arguments as? NSNumber)?.uint64Value)
        result(nil)
      case "runtimeFormPreview":
        if let fields = call.arguments as? [String: Any],
           let session = fields["session"] as? NSNumber, let slot = fields["slot"] as? Int,
           let requestID = fields["requestId"] as? Int {
          playback.requestMajiroFormPreview(session.uint64Value, slot: slot, requestID: requestID)
        }
        result(nil)
      case "majiroWindowCommand":
        if let fields = call.arguments as? [String: Any],
           let session = fields["session"] as? NSNumber, let command = fields["command"] as? String {
          playback.majiroWindowCommand(session.uint64Value, command: command)
        }
        result(nil)
      case "gameTextInputEdit":
        playback.editGameText(call.arguments as? [String: Any], result: result)
      case "xsystemModifier":
        playback.xsystemModifier(call.arguments as? [String: Any], result: result)
      case "softPalNameChanged":
        if let fields = call.arguments as? [String: Any],
           let session = fields["session"] as? NSNumber, let value = fields["argument"] as? String {
          playback.softPalNameChanged(session.uint64Value, value: value)
        }
        result(nil)
      case "siglusPad":
        if let fields = call.arguments as? [String: Any], let session = fields["session"] as? NSNumber {
          playback.siglusPad(session.uint64Value, button: fields["button"] as? Int, down: fields["down"] as? Bool == true)
        }
        result(nil)
      case "siglusControllerBlock":
        if let fields = call.arguments as? [String: Any], let session = fields["session"] as? NSNumber,
           let blocked = fields["blocked"] as? Bool {
          playback.setSiglusControllerBlocked(session.uint64Value, blocked: blocked)
        }
        result(nil)
      case "siglusSavePreview":
        guard let fields = call.arguments as? [String: Any], let session = fields["session"] as? NSNumber,
              let previewID = fields["previewId"] as? String else { result(false); return }
        playback.saveSiglusPreview(session.uint64Value, previewID: previewID, result: result)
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
                              kind: SelectionKind = .location, result: @escaping FlutterResult) {
    guard pendingSelection == nil, coverPhoto == nil, runtimeFileDialog == nil,
          let presenter = filePresenter() else {
      result(Self.importError(nil))
      return
    }
    pendingSelection = result
    pendingSelectionKind = kind
    if let directory, directory.startAccessingSecurityScopedResource() {
      pickerDirectoryScope = directory
    }
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
    selectionPicker = picker
    picker.delegate = self
    picker.directoryURL = directory
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  private func chooseRuntimeDocument(_ fields: [String: String], completion: @escaping (URL?, URL?) -> Void) {
    if runtimeFileDialog?.isFinishing == true, nextRuntimeFile == nil {
      nextRuntimeFile = (fields, completion)
      return
    }
    guard pendingSelection == nil, coverPhoto == nil, runtimeFileDialog == nil,
          let presenter = filePresenter() else {
      completion(nil, nil)
      return
    }
    let dialog = RuntimeFileDialog(fields, presenter: presenter) { [weak self] resource, destination in
      self?.runtimeFileDialog = nil
      completion(resource, destination)
      if let self, let next = self.nextRuntimeFile {
        self.nextRuntimeFile = nil
        self.chooseRuntimeDocument(next.fields, completion: next.reply)
      }
    }
    runtimeFileDialog = dialog
    dialog.start()
  }

  private func cancelRuntimeDocument() {
    if let next = nextRuntimeFile {
      nextRuntimeFile = nil
      next.reply(nil, nil)
    } else {
      runtimeFileDialog?.cancel()
    }
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard controller === selectionPicker else { return }
    guard let url = urls.first else {
      finishSelection(nil)
      return
    }
    switch pendingSelectionKind {
    case .saveExport:
      finishSelection(true)
      return
    case .pathOnly:
      finishSelection(url.path)
      return
    case .legacyGameCards:
      guard let reply = takeSelection() else { return }
      let scoped = url.startAccessingSecurityScopedResource()
      inspections.async {
        let answer = Self.readLegacyGameCards(url)
        if scoped { url.stopAccessingSecurityScopedResource() }
        DispatchQueue.main.async { reply(answer) }
      }
      return
    case .location:
      break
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
    if controller === selectionPicker { finishSelection(nil) }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if let selection = coverPhoto, presentationController.presentedViewController === selection.picker {
      coverPhoto = nil
      selection.reply(nil)
      return
    }
    if presentationController.presentedViewController === selectionPicker { finishSelection(nil) }
  }

  private func chooseCoverPhoto(_ game: [String: String], result: @escaping FlutterResult) {
    guard pendingSelection == nil, coverPhoto == nil, runtimeFileDialog == nil,
          let presenter = filePresenter() else {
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

  private func takeSelection() -> FlutterResult? {
    let result = pendingSelection
    pendingSelection = nil
    pendingSelectionKind = .location
    selectionPicker = nil
    pickerDirectoryScope?.stopAccessingSecurityScopedResource()
    pickerDirectoryScope = nil
    return result
  }

  private func finishSelection(_ value: Any?) {
    takeSelection()?(value)
  }

  nonisolated private static func readLegacyGameCards(_ url: URL) -> Any {
    var cards: [[String: Any]]?
    NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: nil) { readable in
      cards = readable.withUnsafeFileSystemRepresentation { path in
        Self.decodeJSON(aether_game_cards_read_json(path), free: aether_game_cards_free_json) as? [[String: Any]]
      }
    }
    if let cards { return cards }
    return Self.saveError("game_cards_invalid")
  }

  private func presentSaveArchive(_ identifier: String, previous: Bool,
                                  result: @escaping FlutterResult) {
    guard let archive = Self.saveArchiveURL(identifier, previous: previous),
          FileManager.default.fileExists(atPath: archive.path) else {
      result(Self.saveError("save_file_access"))
      return
    }
    presentFileExport(archive, share: true, result: result)
  }

  private func presentFileExport(_ file: URL, share: Bool = false, result: @escaping FlutterResult) {
    guard pendingSelection == nil, coverPhoto == nil, runtimeFileDialog == nil,
          let presenter = filePresenter() else {
      result(Self.saveError("export_busy"))
      return
    }
    pendingSelection = result
    if share {
      let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      sheet.completionWithItemsHandler = { _, completed, _, error in
        if let error { self.finishSelection(Self.saveError("write_failed", error)) }
        else { self.finishSelection(completed ? true : nil) }
      }
      if let popover = sheet.popoverPresentationController {
        popover.sourceView = presenter.view
        let bounds = presenter.view.bounds
        popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      presenter.present(sheet, animated: true)
      return
    }
    pendingSelectionKind = .saveExport
    let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
    selectionPicker = picker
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
    guard pendingSelection == nil, runtimeFileDialog == nil,
          let id, let archive = Self.saveArchiveURL(id, previous: false),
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

  private func chooseMinoriRecoveryFolder(_ game: [String: String], playback: RuntimePlayback,
                                          result: @escaping FlutterResult) {
    playback.performWhileIdle({ true }, busyCode: "save_busy") { availability in
      if let error = availability as? FlutterError {
        result(error)
        return
      }
      guard self.pendingSelection == nil, self.coverPhoto == nil, self.runtimeFileDialog == nil else {
        result(Self.saveError("save_busy"))
        return
      }
      self.chooseLocation([.folder]) { reply in
        guard let reply else { result(nil); return }
        guard let source = reply as? [String: String] else {
          result(Self.saveError("unsafe_path"))
          return
        }
        playback.performWhileIdle({ Self.recoverMinoriSaves(game, from: source) },
                                  busyCode: "save_busy", result: result)
      }
    }
  }

  nonisolated private static func recoverMinoriSaves(_ game: [String: String],
                                                     from selection: [String: String]) -> Any {
    guard let source = try? location(selection, rebaseManagedLibrary: false) else {
      return saveError("unsafe_path")
    }
    let targetLocation: GameLocation
    do {
      guard let location = try gameLocation(game) else { return saveError("unsafe_path") }
      targetLocation = location
    } catch CocoaError.fileReadNoSuchFile {
      return saveError("game_directory_missing")
    } catch {
      return saveError("unsafe_path")
    }
    let target = targetLocation.scopeURL
    let sourceAccess = source.startAccessingSecurityScopedResource()
    let targetAccess = target.startAccessingSecurityScopedResource()
    defer {
      if targetAccess { target.stopAccessingSecurityScopedResource() }
      if sourceAccess { source.stopAccessingSecurityScopedResource() }
    }
    var report: [String: Any]?
    var accessError: NSError?
    NSFileCoordinator().coordinate(readingItemAt: source, options: [], writingItemAt: target,
                                   options: [], error: &accessError) { legacy, game in
      guard targetLocation.item(in: game) != nil,
            let reply = aether_recover_minori_legacy_saves(game.path, legacy.path) else { return }
      defer { aether_save_exchange_free(reply) }
      let data = Data(bytes: reply, count: strlen(reply))
      report = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    if let report, report["error"] is String { return report }
    return saveError(accessError == nil ? "write_failed" : "unsafe_path")
  }

  nonisolated private static func exchangeSaves(_ arguments: [String: String], restore: Bool) -> Any {
    guard let title = arguments["title"], let runtime = arguments["runtime"] else {
      return saveError("save_location_unavailable")
    }
    let game: GameLocation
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
    let scopeURL = game.scopeURL
    let gameAccess = scopeURL.startAccessingSecurityScopedResource()
    defer { if gameAccess { scopeURL.stopAccessingSecurityScopedResource() } }
    let coordinator = NSFileCoordinator()
    var accessError: NSError?
    var report: [String: Any]?
    func exchange(_ coordinatedURL: URL, _ archive: URL) {
      guard let item = game.item(in: coordinatedURL) else { return }
      let result = aether_save_exchange_ios_game(item.path, user.path, title, runtime,
        game.directFile == nil ? (arguments["launchFile"] ?? "") : "",
        archive.path, restore ? output.path : nil, managedLibrary.path, game.priorRoot(arguments["path"]) ?? "")
      if let result {
        defer { aether_save_exchange_free(result) }
        let data = Data(bytes: result, count: strlen(result))
        report = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
      }
    }
    if restore {
      var selected = ["path": arguments["archivePath"] ?? ""]
      selected["bookmark"] = arguments["archiveBookmark"]
      guard let archive = try? selectedArchiveLocation(selected) else { return saveError("save_file_access") }
      let archiveAccess = archive.startAccessingSecurityScopedResource()
      defer { if archiveAccess { archive.stopAccessingSecurityScopedResource() } }
      coordinator.coordinate(readingItemAt: archive, options: [], writingItemAt: scopeURL,
                             options: [], error: &accessError) { source, target in
        exchange(target, source)
      }
    } else {
      coordinator.coordinate(readingItemAt: scopeURL, options: [], error: &accessError) { source in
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
        Self.decodeJSON(aether_ios_inspect_game_with_startup_script(
          location, arguments["previousRuntime"] ?? "", arguments["startupScript"]))
      }
    }
  }

  nonisolated private static func jsonObject(_ result: UnsafePointer<CChar>?) -> Any? {
    guard let result else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(bytes: result, count: strlen(result)))
  }

  nonisolated private static func decodeJSON(
      _ result: UnsafeMutablePointer<CChar>?, free: (UnsafeMutablePointer<CChar>?) -> Void = aether_ios_free_import
  ) -> Any? {
    guard let result else { return nil }
    defer { free(result) }
    return jsonObject(result)
  }

  private static func encodeRenderPreference(_ value: Any?) -> String? {
    guard let fields = value as? [String: Any], JSONSerialization.isValidJSONObject(fields),
          let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
    return String(data: data, encoding: .utf8)
  }

  nonisolated private static func manageXsystemMods(
      _ arguments: [String: String], operation: String, source: [String: String]? = nil) -> Any {
    guard let runtime = arguments["runtime"], let selection = try? gameLocation(arguments) else {
      return saveError("invalid_game")
    }
    let game = selection.scopeURL
    let gameScope = game.startAccessingSecurityScopedResource()
    defer { if gameScope { game.stopAccessingSecurityScopedResource() } }
    guard selection.item(in: game) != nil else { return saveError("invalid_game") }
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var reply: Any?
    func run(_ root: URL, _ argument: String) {
      guard let json = aether_xsystem_mods_run(root.path, runtime, operation, argument) else { return }
      defer { aether_xsystem_mods_free(json) }
      reply = try? JSONSerialization.jsonObject(with: Data(bytes: json, count: strlen(json)))
    }
    if let source {
      guard let selected = try? location(source, rebaseManagedLibrary: false) else {
        return saveError("invalid_source")
      }
      let sourceScope = selected.startAccessingSecurityScopedResource()
      defer { if sourceScope { selected.stopAccessingSecurityScopedResource() } }
      let rootPath = game.resolvingSymlinksInPath().standardizedFileURL.path
      let sourcePath = selected.resolvingSymlinksInPath().standardizedFileURL.path
      if rootPath == sourcePath || sourcePath.hasPrefix(rootPath + "/") || rootPath.hasPrefix(sourcePath + "/") {
        return saveError("source_overlaps_game")
      }
      coordinator.coordinate(readingItemAt: selected, options: [], writingItemAt: game, options: [],
                             error: &coordinationError) { readable, writable in
        run(writable, readable.path)
      }
    } else {
      coordinator.coordinate(writingItemAt: game, options: [], error: &coordinationError) { writable in
        run(writable, arguments["modId"] ?? "")
      }
    }
    return reply ?? saveError("io_failed", coordinationError)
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
      let writesGame = ["setGameEncoding", "importGameFont", "resetGameFont"].contains(method)
      return withLocation(game, writing: writesGame) { root in
        let value = source?.path ?? game["encoding"] ?? ""
        let runtime = game["runtime"] ?? "onscripter"
        guard let reply = decodeJSON(aether_ios_game_text_in_library(root.path, runtime, method, value, appStorage().path))
            as? [String: Any] else {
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
    if method == "importGameFont" || method == "importGameTextTransfer" {
      var source = ["path": game["sourcePath"] ?? ""]
      source["bookmark"] = game["sourceBookmark"]
      return withLocation(source) { update($0) }
    }
    return update(nil)
  }

  private func processArchive(_ arguments: [String: String], extract: Bool, playback: RuntimePlayback,
                              result: @escaping FlutterResult) {
    guard archiveJob == nil, let job = aether_archive_job_create() else {
      result(FlutterError(code: "archive_busy", message: nil, details: nil))
      return
    }
    archiveJob = job
    let finish: FlutterResult = { details in
      self.archiveJob = nil
      aether_archive_job_destroy(job)
      result(details)
    }
    if extract && ["destinationPath", "destinationBookmark", "layout", "conflict"].contains(where: { arguments[$0] != nil }) {
      playback.performWhileIdle({ Self.placeArchive(job, arguments) }, busyCode: "archive_busy", result: finish)
      return
    }
    inspections.async {
      let details = Self.withLocation(arguments, selectedArchive: true) { readable in
        let password = arguments["password"] ?? ""
        let json = extract
          ? aether_archive_job_extract(job, readable.path, Self.managedLibrary.path, password)
          : aether_archive_job_inspect(job, readable.path, password)
        return Self.archiveReply(json)
      }
      DispatchQueue.main.async { finish(details) }
    }
  }

  nonisolated private static func archiveReply(_ json: UnsafeMutablePointer<CChar>?,
                                              destination: URL? = nil, bookmark: String? = nil) -> Any? {
    guard var reply = decodeJSON(json, free: aether_archive_free_result) as? [String: Any] else { return nil }
    if let path = reply["gamePath"] as? String, !path.isEmpty {
      let item = URL(fileURLWithPath: path)
      let folder = reply["directFile"] is String ? item.deletingLastPathComponent() : item
      if let bookmark, folder.resolvingSymlinksInPath().standardizedFileURL.path ==
          destination?.resolvingSymlinksInPath().standardizedFileURL.path {
        reply["bookmark"] = bookmark
      } else if let data = try? folder.bookmarkData(options: .minimalBookmark) {
        reply["bookmark"] = data.base64EncodedString()
      } else if !isManagedLocation(folder) {
        return importError(CocoaError(.fileReadNoPermission))
      }
    }
    return reply
  }

  nonisolated private static func placeArchive(_ job: OpaquePointer, _ arguments: [String: String]) -> Any {
    var destination = ["path": arguments["destinationPath"] ?? ""]
    destination["bookmark"] = arguments["destinationBookmark"]
    do {
      guard let source = try archivePlacementLocation(arguments, allowRebase: false),
            let folder = try archivePlacementLocation(destination, allowRebase: arguments["destinationFromLibrary"] == "true")
      else { return importError(CocoaError(.fileReadNoPermission)) }
      let sourceScope = source.startAccessingSecurityScopedResource()
      defer { if sourceScope { source.stopAccessingSecurityScopedResource() } }
      let folderScope = folder.startAccessingSecurityScopedResource()
      defer { if folderScope { folder.stopAccessingSecurityScopedResource() } }
      let layout = arguments["layout"] ?? "direct"
      let conflict = arguments["conflict"] ?? "keep"
      guard ["direct", "strip"].contains(layout), ["keep", "skip", "stop", "replace"].contains(conflict),
            try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return importError(nil) }
      let managedDestination = isManagedLocation(folder)
      var details: Any?
      var error: NSError?
      NSFileCoordinator().coordinate(readingItemAt: source, options: [], writingItemAt: folder, options: [],
                                     error: &error) { readable, writable in
        guard !managedDestination || isManagedLocation(writable) else { return }
        let json = aether_archive_job_extract_to(job, readable.path, writable.path, arguments["password"] ?? "",
                                                 layout, conflict)
        details = archiveReply(json, destination: writable, bookmark: arguments["destinationBookmark"])
      }
      return details ?? importError(error)
    } catch {
      return importError(error)
    }
  }

  nonisolated private static func withLocation(
      _ arguments: [String: String], writing: Bool = false, selectedArchive: Bool = false,
      operation: (URL) -> Any?) -> Any {
    do {
      let selected = try selectedArchive
        ? selectedArchiveLocation(arguments).map { GameLocation(scopeURL: $0) }
        : gameLocation(arguments, requireManagedDirectory: false)
      guard let selection = selected else {
        return importError(nil)
      }
      let url = selection.scopeURL
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      var details: Any?
      var accessError: NSError?
      let coordinator = NSFileCoordinator()
      if writing {
        coordinator.coordinate(writingItemAt: url, options: [], error: &accessError) { writable in
          details = selection.item(in: writable).flatMap(operation)
        }
      } else {
        coordinator.coordinate(readingItemAt: url, options: [], error: &accessError) { readable in
          details = selection.item(in: readable).flatMap(operation)
        }
      }
      if let details { return details }
      return importError(accessError)
    } catch {
      return importError(error)
    }
  }

  nonisolated private static func location(_ arguments: [String: String],
                                           rebaseManagedLibrary: Bool = true) throws -> URL? {
    guard let path = arguments["path"], !path.isEmpty else { return nil }
    let stored = URL(fileURLWithPath: path)
    if rebaseManagedLibrary, let managed = managedGameLocation(stored) { return managed }
    guard let encoded = arguments["bookmark"] else { return stored }
    return try resolveBookmark(encoded)
  }

  nonisolated private static func resolveBookmark(_ encoded: String) throws -> URL? {
    guard let data = Data(base64Encoded: encoded) else { return nil }
    var stale = false
    return try URL(resolvingBookmarkData: data, options: .withoutUI,
                   relativeTo: nil, bookmarkDataIsStale: &stale)
  }

  nonisolated private static func selectedArchiveLocation(_ arguments: [String: String]) throws -> URL? {
    guard let path = arguments["path"], path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
    return try location(arguments, rebaseManagedLibrary: false)
  }

  nonisolated private static func archivePlacementLocation(_ arguments: [String: String],
                                                           allowRebase: Bool) throws -> URL? {
    if arguments["bookmark"] != nil {
      do {
        if let selected = try selectedArchiveLocation(arguments) { return selected }
      } catch where allowRebase {
        // A stored library card may still carry a bookmark for the previous app container.
      }
      if !allowRebase { return nil }
    }
    guard let path = arguments["path"], path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
    let stored = URL(fileURLWithPath: path)
    if isManagedLocation(stored) { return stored }
    return allowRebase ? managedGameLocation(stored) : nil
  }

  nonisolated private static func gameLocation(_ arguments: [String: String],
                                               requireManagedDirectory: Bool = true) throws -> GameLocation? {
    guard let path = arguments["path"], !path.isEmpty else { return nil }
    let stored = URL(fileURLWithPath: path)
    let direct = arguments["directFile"]
    if let direct {
      guard !direct.isEmpty, direct == stored.lastPathComponent, !direct.contains("/"), !direct.contains("\\"),
            !direct.utf8.contains(0) else { return nil }
    }
    let bookmark = arguments["bookmark"]
    var bookmarkError: Error?
    if let bookmark, !isManagedLocation(stored) {
      do {
        if let resolved = try resolveBookmark(bookmark) { return GameLocation(scopeURL: resolved, directFile: direct) }
      } catch {
        bookmarkError = error
      }
    }
    if let managed = managedGameLocation(stored) {
      if let direct { return GameLocation(scopeURL: managed.deletingLastPathComponent(), directFile: direct) }
      if requireManagedDirectory {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: managed.path, isDirectory: &isDirectory),
              isDirectory.boolValue else { throw CocoaError(.fileReadNoSuchFile) }
      }
      return GameLocation(scopeURL: managed)
    }
    if let bookmarkError { throw bookmarkError }
    guard direct == nil, bookmark == nil else { return nil }
    return GameLocation(scopeURL: stored)
  }

  nonisolated private static func dedicatedGameLocation(_ arguments: [String: String]) throws -> URL? {
    guard arguments["directFile"] == nil else { return nil }
    return try gameLocation(arguments)?.scopeURL
  }

  // The device's application-container UUID can change across installations.
  // Only rebase the app-owned Documents/Games layout. Other locations keep
  // using their original security-scoped bookmarks.
  nonisolated private static func isManagedLocation(_ url: URL) -> Bool {
    let library = managedLibrary
    guard (try? library.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return false }
    let root = library.resolvingSymlinksInPath().standardizedFileURL.path
    let path = url.resolvingSymlinksInPath().standardizedFileURL.path
    return path == root || path.hasPrefix(root + "/")
  }

  nonisolated private static func managedGameLocation(_ stored: URL) -> URL? {
    let current = managedLibrary.standardizedFileURL.path
    let storedPath = stored.standardizedFileURL.path
    if storedPath == current || storedPath.hasPrefix(current + "/") {
      return isManagedLocation(stored) ? stored : nil
    }
    var path = stored.standardizedFileURL.path
    if path.hasPrefix("/private/") { path.removeFirst("/private".count) }
    let components = path.split(separator: "/").map(String.init)
    let sandbox = ["var", "mobile", "Containers", "Data", "Application"]
    guard components.count >= 9, Array(components.prefix(5)) == sandbox,
          UUID(uuidString: components[5]) != nil,
          components[6] == "Documents", components[7] == "Games",
          let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
    else { return nil }
    let rebased = components.dropFirst(7).reduce(documents) { $0.appendingPathComponent($1) }
    return isManagedLocation(rebased) ? rebased : nil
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
      guard let selection = try gameLocation(arguments, requireManagedDirectory: false) else {
        return saveError("cache_file_access")
      }
      let scopeURL = selection.scopeURL
      let scoped = scopeURL.startAccessingSecurityScopedResource()
      defer { if scoped { scopeURL.stopAccessingSecurityScopedResource() } }
      guard let game = selection.item(in: scopeURL) else { return saveError("cache_file_access") }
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

  nonisolated static func localized(_ en: String, _ zh: String) -> String {
    Locale.preferredLanguages.first?.hasPrefix("zh") == true ? zh : en
  }
}

@MainActor
private final class RuntimeFileDialog: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
  private static let files = DispatchQueue(label: "org.github.krkr2.flutter.runtime.files",
                                           qos: .utility, attributes: .concurrent)
  private weak var presenter: UIViewController?
  private weak var modal: UIViewController?
  private var completion: ((URL?, URL?) -> Void)?
  private var directoryScope: URL?
  private var saveName: String?
  private let saving: Bool
  private let title: String
  private let initial: String
  private let preferredExtension: String
  private let choosingFont: Bool
  private let folder: Int

  var isFinishing: Bool { completion == nil }

  init(_ fields: [String: String], presenter: UIViewController, completion: @escaping (URL?, URL?) -> Void) {
    self.presenter = presenter
    self.completion = completion
    saving = fields["save"] == "1"
    initial = (fields["initial"] ?? "").replacingOccurrences(of: "\\", with: "/")
    preferredExtension = fields["extension"] ?? ""
    choosingFont = fields["font"] == "1"
    folder = Int(fields["folder"] ?? "") ?? 0
    let requestedTitle = fields["title"] ?? ""
    title = requestedTitle.isEmpty
      ? (saving ? AppDelegate.localized("Save File", "保存文件") : AppDelegate.localized("Open File", "打开文件"))
      : requestedTitle
  }

  func start() {
    if choosingFont {
      browse([.font])
      return
    }
    let name = initial.hasSuffix("/") ? "" : (initial as NSString).lastPathComponent
    if saving {
      enterName(name)
      return
    }
    let hint = name.isEmpty ? nil : AppDelegate.localized("Suggested file: \(name)", "建议文件：\(name)")
    let alert = UIAlertController(title: title, message: hint, preferredStyle: .alert)
    if !preferredExtension.isEmpty, let type = UTType(filenameExtension: preferredExtension, conformingTo: .data) {
      alert.addAction(UIAlertAction(title: AppDelegate.localized(
        ".\(preferredExtension) Files", ".\(preferredExtension) 文件"), style: .default) { [weak self, weak alert] _ in
        guard let alert else { return }
        self?.afterAlert(alert) { self?.browse([type]) }
      })
    }
    alert.addAction(UIAlertAction(title: AppDelegate.localized("All Files", "所有文件"), style: .default) { [weak self, weak alert] _ in
      guard let alert else { return }
      self?.afterAlert(alert) { self?.browse([.data]) }
    })
    addCancel(to: alert)
    present(alert)
  }

  func cancel() { finish() }

  private func addCancel(to alert: UIAlertController) {
    alert.addAction(UIAlertAction(title: AppDelegate.localized("Cancel", "取消"), style: .cancel) { [weak self, weak alert] _ in
      guard let alert else { return }
      self?.afterAlert(alert) { self?.finish() }
    })
  }

  private func enterName(_ name: String, in directory: URL? = nil) {
    let hint = preferredExtension.isEmpty ? nil : AppDelegate.localized(
      "Default extension: .\(preferredExtension)", "默认扩展名：.\(preferredExtension)")
    let alert = UIAlertController(title: title, message: hint, preferredStyle: .alert)
    alert.addTextField { field in
      field.text = name
      field.placeholder = AppDelegate.localized("Filename", "文件名")
      field.autocapitalizationType = .none
      field.autocorrectionType = .no
    }
    guard let field = alert.textFields?.first else { finish(); return }
    let action = UIAlertAction(title: directory == nil
      ? AppDelegate.localized("Choose Folder", "选择文件夹") : AppDelegate.localized("Save", "保存"),
      style: .default) { [weak self, weak field, weak alert] _ in
      guard let self, let alert, let name = self.filename(field?.text) else { return }
      self.afterAlert(alert) {
        if let directory { self.checkDestination(in: directory, name: name) }
        else { self.saveName = name; self.browse([.folder]) }
      }
    }
    action.isEnabled = filename(field.text) != nil
    field.addAction(UIAction { [weak self, weak field, weak action] _ in
      action?.isEnabled = self?.filename(field?.text) != nil
    }, for: .editingChanged)
    alert.addAction(action)
    addCancel(to: alert)
    present(alert)
  }

  private func filename(_ name: String?) -> String? {
    guard let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
          !name.contains("\0") else { return nil }
    if !preferredExtension.isEmpty, !preferredExtension.contains("/"), !preferredExtension.contains("\\"),
       !preferredExtension.contains("\0"), (name as NSString).pathExtension.isEmpty {
      return name + "." + preferredExtension
    }
    return name
  }

  private func browse(_ types: [UTType]) {
    let initial = self.initial
    let folder = self.folder
    Self.files.async { [weak self] in
      let directory = Self.startingDirectory(initial, folder: folder)
      DispatchQueue.main.async {
        guard let self, self.completion != nil else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types)
        if let directory, directory.startAccessingSecurityScopedResource() { self.directoryScope = directory }
        picker.directoryURL = directory
        picker.delegate = self
        picker.presentationController?.delegate = self
        picker.shouldShowFileExtensions = true
        self.present(picker)
      }
    }
  }

  nonisolated private static func startingDirectory(_ initial: String, folder: Int) -> URL? {
    let files = FileManager.default
    if initial.hasPrefix("/") {
      let path = initial.hasSuffix("/") ? initial : (initial as NSString).deletingLastPathComponent
      let directory = URL(fileURLWithPath: path, isDirectory: true)
      var isDirectory: ObjCBool = false
      if files.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { return directory }
    }
    let kind: FileManager.SearchPathDirectory
    switch folder & 0xff {
    case 0x00, 0x10: kind = .desktopDirectory
    case 0x0d: kind = .musicDirectory
    case 0x0e: kind = .moviesDirectory
    case 0x27: kind = .picturesDirectory
    case 0x1a, 0x1c, 0x23: kind = .applicationSupportDirectory
    default: kind = .documentDirectory
    }
    for directory in files.urls(for: kind, in: .userDomainMask) {
      var isDirectory: ObjCBool = false
      if files.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue { return directory }
    }
    return files.urls(for: .documentDirectory, in: .userDomainMask).first
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard modal === controller else { return }
    guard let selection = urls.first else { finish(); return }
    if let saveName {
      dismiss(controller) { [weak self] in self?.checkDestination(in: selection, name: saveName) }
    } else {
      finish(resource: selection, destination: selection)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    if modal === controller { finish() }
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    if modal === presentationController.presentedViewController { finish() }
  }

  private enum Destination { case available, existingFile, unavailable }

  nonisolated private static func destination(in directory: URL, name: String) -> Destination {
    let scoped = directory.startAccessingSecurityScopedResource()
    defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
    var result = Destination.unavailable
    var error: NSError?
    NSFileCoordinator().coordinate(readingItemAt: directory, options: .withoutChanges, error: &error) { folder in
      let files = FileManager.default
      guard files.isWritableFile(atPath: folder.path) else { return }
      let path = folder.appendingPathComponent(name, isDirectory: false).path
      do {
        let attributes = try files.attributesOfItem(atPath: path)
        if attributes[.type] as? FileAttributeType == .typeRegular, files.isWritableFile(atPath: path) {
          result = .existingFile
        }
      } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
        result = .available
      } catch {}
    }
    return error == nil ? result : .unavailable
  }

  private func checkDestination(in directory: URL, name: String) {
    guard completion != nil else { return }
    Self.files.async { [weak self] in
      let status = Self.destination(in: directory, name: name)
      DispatchQueue.main.async {
        guard let self, self.completion != nil else { return }
        let path = directory.appendingPathComponent(name, isDirectory: false)
        switch status {
        case .available: self.finish(resource: directory, destination: path)
        case .existingFile, .unavailable: self.confirmDestination(status, in: directory, path: path, name: name)
        }
      }
    }
  }

  private func confirmDestination(_ status: Destination, in directory: URL, path: URL, name: String) {
    let existing = status == .existingFile
    let title = existing ? AppDelegate.localized("Replace “\(name)”?", "替换“\(name)”？")
      : AppDelegate.localized("“\(name)” cannot be saved in this folder.", "无法将“\(name)”保存到此文件夹。")
    let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
    if existing {
      alert.addAction(UIAlertAction(title: AppDelegate.localized("Replace", "替换"), style: .destructive) { [weak self, weak alert] _ in
        guard let alert else { return }
        self?.afterAlert(alert) { self?.finish(resource: directory, destination: path) }
      })
    }
    alert.addAction(UIAlertAction(title: AppDelegate.localized("Choose Another Name", "使用其他名称"),
                                  style: .default) { [weak self, weak alert] _ in
      guard let alert else { return }
      self?.afterAlert(alert) { self?.enterName(name, in: directory) }
    })
    if !existing {
      alert.addAction(UIAlertAction(title: AppDelegate.localized("Choose Another Folder", "选择其他文件夹"),
                                    style: .default) { [weak self, weak alert] _ in
        guard let self, let alert else { return }
        self.afterAlert(alert) { self.saveName = name; self.browse([.folder]) }
      })
    }
    addCancel(to: alert)
    present(alert)
  }

  private func present(_ controller: UIViewController) {
    guard completion != nil, let presenter, presenter.presentedViewController == nil else { finish(); return }
    modal = controller
    presenter.present(controller, animated: true) {
      if self.completion == nil, controller.presentingViewController != nil, !controller.isBeingDismissed {
        controller.dismiss(animated: true)
      }
    }
  }

  private func afterAlert(_ alert: UIAlertController, then next: @escaping () -> Void) {
    DispatchQueue.main.async {
      guard self.completion != nil, self.modal === alert else { return }
      self.dismiss(alert, then: next)
    }
  }

  private func dismiss(_ controller: UIViewController, then next: @escaping () -> Void) {
    if let picker = controller as? UIDocumentPickerViewController {
      picker.presentationController?.delegate = nil
      picker.delegate = nil
    }
    let complete = {
      if self.modal === controller {
        self.modal = nil
        self.directoryScope?.stopAccessingSecurityScopedResource()
        self.directoryScope = nil
      }
      next()
    }
    if controller.isBeingDismissed, let transition = controller.transitionCoordinator,
       transition.animate(alongsideTransition: nil, completion: { _ in complete() }) { return }
    if controller.presentingViewController != nil {
      controller.dismiss(animated: true, completion: complete)
    } else {
      complete()
    }
  }

  private func finish(resource: URL? = nil, destination: URL? = nil) {
    guard let completion else { return }
    self.completion = nil
    if let modal {
      dismiss(modal) { completion(resource, destination) }
    } else {
      directoryScope?.stopAccessingSecurityScopedResource()
      directoryScope = nil
      completion(resource, destination)
    }
  }
}
