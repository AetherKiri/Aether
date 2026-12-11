import AVFoundation
import CryptoKit
import Foundation
#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif

// Ruffle's executor stays on the thread that created it. Catalog and UI
// requests enter the same mailbox as the frame clock.
private final class FlashMailbox {
  private let condition = NSCondition()
  private var pending: [() -> Void] = []
  private var stopped = false

  func post(_ command: @escaping () -> Void) {
    condition.lock()
    pending.append(command)
    condition.signal()
    condition.unlock()
  }

  func stop() {
    condition.lock()
    stopped = true
    condition.signal()
    condition.unlock()
  }

  func run(pulse: () -> Bool) {
    var deadline: UInt64 = 0
    while true {
      condition.lock()
      if pending.isEmpty && !stopped {
        let now = DispatchTime.now().uptimeNanoseconds
        if deadline == 0 {
          condition.wait()
        } else if deadline > now {
          _ = condition.wait(until: Date(timeIntervalSinceNow: Double(deadline - now) / 1_000_000_000))
        }
      }
      let commands = pending
      pending.removeAll(keepingCapacity: true)
      let finished = stopped
      condition.unlock()
      if finished { return }
      autoreleasepool {
        for command in commands { command() }
        let now = DispatchTime.now().uptimeNanoseconds
        if now >= deadline {
          deadline = pulse() ? now + 16_666_667 : 0
        }
      }
    }
  }
}

final class FlashPlayback {
  private weak var registry: FlutterTextureRegistry?
  private let mailbox = FlashMailbox()
  private var session: OpaquePointer?
  private var scopedRoot: URL?
  private var texture: MediaTexture?
  private var textureID: Int64?
  private var frame = aether_flash_frame()
  private var audio: FlashAudio?
  private var error: FlutterError?
  private var paused = false
  private var foreground = true
  private var lastTick: UInt64 = 0

  init(registry: FlutterTextureRegistry) {
    self.registry = registry
    let mailbox = self.mailbox
    let thread = Thread { [weak self] in mailbox.run { self?.tick() ?? false } }
    thread.name = "org.github.krkr2.flutter.flash"
    thread.qualityOfService = .userInitiated
    thread.start()
  }

  deinit { mailbox.stop() }

  func post(_ command: @escaping () -> Void) { mailbox.post(command) }

  func matches(_ candidate: Any?) -> Bool {
    guard let id = candidate as? Int64 else { return false }
    return textureID == id
  }

  func open(_ path: String, from root: URL) -> Any {
    close()
    guard let registry, let session = aether_flash_session_create() else {
      return failure("Could not create the Flash session.")
    }
    self.session = session
    if root.startAccessingSecurityScopedResource() { scopedRoot = root }
    do {
      let movie = URL(fileURLWithPath: path)
      let files = FileManager.default
      let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                  appropriateFor: nil, create: true)
      let bank = try saveBank(for: movie, support: support)
      let previous: URL?
#if os(iOS)
      previous = files.urls(for: .documentDirectory, in: .userDomainMask).first?
        .appendingPathComponent("flash_saves", isDirectory: true)
#else
      previous = support.appendingPathComponent("Godot/app_userdata/AetherKiri/flash_saves", isDirectory: true)
#endif
      let legacy: String
      if let previous,
         let values = try? previous.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
         values.isDirectory == true, values.isSymbolicLink != true {
        legacy = previous.path
      } else {
        legacy = ""
      }
      let font = Bundle.main.url(forResource: "aetherkiri-runtime-cjk", withExtension: "otf")?.path ?? ""
      var opened = false
      var coordinationError: NSError?
      NSFileCoordinator().coordinate(readingItemAt: movie, options: [], error: &coordinationError) { readable in
        opened = aether_flash_session_open(session, readable.path, bank.path, legacy, font)
      }
      guard opened else {
        let reason = coordinationError.map { failure($0.localizedDescription) } ?? nativeFailure()
        close()
        return reason
      }
    } catch {
      close()
      return failure(error.localizedDescription)
    }
    let texture = MediaTexture()
    self.texture = texture
    guard updateTexture() else {
      close()
      return failure("Could not create the Flash texture.")
    }
    textureID = DispatchQueue.main.sync { registry.register(texture) }
    notifyTexture()
    audio = FlashAudio()
    audio?.resume()
    lastTick = DispatchTime.now().uptimeNanoseconds
    return state() ?? failure("Could not start Flash playback.")
  }

  func state() -> Any? {
    if let error { return error }
    guard let textureID else { return nil }
    return [
      "textureId": textureID, "width": frame.width, "height": frame.height,
      "paused": paused
    ] as [String: Any]
  }

  func setPaused(_ value: Bool) -> Any? {
    paused = value
    applyPause()
    return state()
  }

  func setForeground(_ value: Bool) {
    foreground = value
    applyPause()
  }

  func input(_ arguments: [String: Any]) {
    guard foreground, !paused, let code = arguments["kind"] as? UInt32 else { return }
    _ = aether_flash_session_input(session, aether_flash_input_kind(rawValue: code),
        arguments["x"] as? Double ?? 0, arguments["y"] as? Double ?? 0,
        arguments["code"] as? UInt32 ?? 0, arguments["unicode"] as? UInt32 ?? 0)
  }

  func close() {
    audio?.stop()
    audio = nil
    aether_flash_session_destroy(session)
    session = nil
    scopedRoot?.stopAccessingSecurityScopedResource()
    scopedRoot = nil
    if let textureID, let registry {
      DispatchQueue.main.sync { registry.unregisterTexture(textureID) }
    }
    textureID = nil
    texture = nil
    frame = aether_flash_frame()
    error = nil
    paused = false
    foreground = true
  }

  private func applyPause() {
    aether_flash_session_set_paused(session, paused || !foreground)
    if !foreground {
      audio?.stop()
    } else if paused {
      audio?.pause()
    } else {
      audio?.resume()
    }
    lastTick = DispatchTime.now().uptimeNanoseconds
  }

  private func tick() -> Bool {
    guard let session, foreground, !paused, error == nil else { return false }
    let now = DispatchTime.now().uptimeNanoseconds
    let elapsed = Double(now - lastTick) / 1_000_000
    lastTick = now
    guard aether_flash_session_tick(session, elapsed) else {
      error = nativeFailure()
      audio?.pause()
      return false
    }
    if updateTexture() { notifyTexture() }
    audio?.fill(session)
    return true
  }

  private func updateTexture() -> Bool {
    var next = aether_flash_frame()
    guard let texture, let bytes = aether_flash_session_frame(session, &next),
          texture.update(bytes, width: next.width, height: next.height, stride: next.stride_bytes) else {
      return false
    }
    frame = next
    return true
  }

  private func notifyTexture() {
    guard let textureID else { return }
    DispatchQueue.main.async { [weak registry] in registry?.textureFrameAvailable(textureID) }
  }

  private func saveBank(for movie: URL, support: URL) throws -> URL {
    let parent = movie.deletingLastPathComponent()
    let local = parent.appendingPathComponent("savedata", isDirectory: true)
    let bank = local.appendingPathComponent("flash", isDirectory: true)
    let key = SHA256.hash(data: Data(parent.standardizedFileURL.path.utf8))
      .map { String(format: "%02x", $0) }.joined()
    let backup = support.appendingPathComponent("Aether/Flash/\(key)", isDirectory: true)
    let files = FileManager.default

    // A file-only grant can create an empty Preview bank. Prefer the adjacent
    // Godot bank once the folder is writable, unless Preview has committed an
    // object or a tombstone.
    if files.fileExists(atPath: backup.path), hasCommittedObjects(in: backup) { return backup }
    if !isLink(local), !isLink(bank),
       (try? files.createDirectory(at: bank, withIntermediateDirectories: true)) != nil {
      let probe = bank.appendingPathComponent(".aether-flash-write-\(UUID().uuidString)")
      if (try? Data().write(to: probe, options: .withoutOverwriting)) != nil {
        try files.removeItem(at: probe)
        return bank
      }
    }
    try files.createDirectory(at: backup, withIntermediateDirectories: true)
    return backup
  }

  private func hasCommittedObjects(in bank: URL) -> Bool {
    let files = FileManager.default
    guard !isLink(bank), let entries = try? files.contentsOfDirectory(atPath: bank.path) else {
      return true
    }
    // Only a published per-object bank counts. A zero-byte object is a
    // tombstone, so its presence matters even when its contents are empty.
    return entries.contains { name in
      let bytes = name.utf8
      guard bytes.count == 64,
            bytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
      let directory = bank.appendingPathComponent(name, isDirectory: true)
      guard !isLink(directory), let contents = try? files.contentsOfDirectory(atPath: directory.path) else {
        return true
      }
      return contents.contains("object.sol")
    }
  }

  private func isLink(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
  }

  private func nativeFailure() -> FlutterError {
    let message = aether_flash_session_error(session).map { String(cString: $0) }
    return failure(message ?? "Flash playback stopped.")
  }

  private func failure(_ message: String) -> FlutterError {
    FlutterError(code: "flash_playback_failed", message: message, details: nil)
  }
}

#if os(macOS)
@objc(AetherHostedFlashAudio)
final class AetherHostedFlashAudio: NSObject {
  private let audio = FlashAudio()

  @objc func fill(_ session: UnsafeMutableRawPointer) {
    audio?.fill(OpaquePointer(session))
  }

  @objc func setPaused(_ paused: Bool) {
    if paused {
      audio?.pause()
    } else {
      audio?.resume()
    }
  }

  @objc func stop() { audio?.stop() }

  @objc(legacyBankForGamePath:)
  static func legacyBank(for gamePath: String) -> String {
    let files = FileManager.default
    guard let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
      return ""
    }
    let godot = support.appendingPathComponent("Godot/app_userdata/AetherKiri", isDirectory: true)
    let games = godot.appendingPathComponent("cache/games", isDirectory: true)
    let game = URL(fileURLWithPath: gamePath).standardizedFileURL
    let identity = game.path.hasPrefix(godot.path + "/")
      ? "user://" + game.path.dropFirst(godot.path.count + 1) : game.path
    func digest(_ value: String) -> String {
      SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func directory(_ url: URL) -> Bool {
      guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
        return false
      }
      return values.isDirectory == true && values.isSymbolicLink != true
    }
    let suffix = "--" + digest(identity).prefix(16)
    let current = ((try? files.contentsOfDirectory(at: games, includingPropertiesForKeys: nil)) ?? [])
      .filter { $0.lastPathComponent.hasSuffix(suffix) && directory($0) }
      .sorted { $0.path < $1.path }
    let oldHash = digest(game.path)
    let previous = [
      games.appendingPathComponent(oldHash, isDirectory: true),
      godot.appendingPathComponent("yuris/\(oldHash)/cache", isDirectory: true),
    ]
    return (current + previous).filter(directory)
      .map { $0.appendingPathComponent("flash", isDirectory: true) }
      .first(where: directory)?.path ?? ""
  }
}
#endif

private final class FlashAudio {
  private let engine = AVAudioEngine()
  private let node = AVAudioPlayerNode()
  private let format: AVAudioFormat
  private let lock = NSLock()
  private var queued = 0
  private var generation = 0
  private var samples = [Float](repeating: 0, count: 2 * 1024)
  #if os(iOS)
  private var audioActive = false
  #endif

  init?() {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2) else { return nil }
    self.format = format
    engine.attach(node)
    engine.connect(node, to: engine.mainMixerNode, format: format)
  }

  func resume() {
    guard !engine.isRunning else { return }
    do {
      #if os(iOS)
      let audio = AVAudioSession.sharedInstance()
      try audio.setCategory(.playback, mode: .default)
      try audio.setActive(true)
      audioActive = true
      #endif
      try engine.start()
    } catch {
      stop()
    }
  }

  func stop() {
    pause()
    engine.stop()
    #if os(iOS)
    if audioActive {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      audioActive = false
    }
    #endif
  }

  func pause() {
    lock.lock()
    generation += 1
    queued = 0
    lock.unlock()
    node.stop()
  }

  func fill(_ session: OpaquePointer) {
    guard engine.isRunning else { return }
    for _ in 0..<3 {
      lock.lock()
      let needsAudio = queued < 3
      let token = generation
      lock.unlock()
      guard needsAudio, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024),
            let channels = buffer.floatChannelData,
            aether_flash_session_audio(session, &samples, 1024) else { break }
      buffer.frameLength = 1024
      for index in 0..<1024 {
        channels[0][index] = samples[index * 2]
        channels[1][index] = samples[index * 2 + 1]
      }
      lock.lock()
      queued += 1
      lock.unlock()
      node.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
        guard let self else { return }
        self.lock.lock()
        if self.generation == token { self.queued -= 1 }
        self.lock.unlock()
      }
    }
    if !node.isPlaying { node.play() }
  }
}
