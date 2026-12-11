import Accelerate
import CoreVideo
import Foundation
#if os(iOS)
import AVFAudio
import Flutter
#else
import FlutterMacOS
#endif

// The catalog queue owns playback and security scope. Flutter obtains a
// separate reference to each pixel buffer on its raster thread.
final class VideoPlayback {
  private let queue: DispatchQueue
  private weak var registry: FlutterTextureRegistry?
  private var session: OpaquePointer?
  private var root: URL?
  private var path: String?
  private var texture: MediaTexture?
  private var textureID: Int64?
  private var timer: DispatchSourceTimer?
  private var lastTick: UInt64 = 0
  private var lastSave: UInt64 = 0
  private var serial: UInt64?
  private var width: UInt32 = 0
  private var height: UInt32 = 0
  private var foreground = true
  private var pausedByUser = false
  private var subtitleTracks: [[String: Any]] = []
  #if os(iOS)
  private var audioActive = false
  #endif

  private let progressKey = "AetherVideoProgress"
  private let resumeThreshold: Int64 = 2_000
  private let completionThreshold: Int64 = 15_000

  init(queue: DispatchQueue, registry: FlutterTextureRegistry) {
    self.queue = queue
    self.registry = registry
  }

  func matches(_ id: Any?) -> Bool {
    guard let id = id as? Int64 else { return false }
    return textureID == id
  }

  func open(_ path: String, from root: URL, legacyPosition: Int64? = nil) -> Any {
    close()
    guard let registry, let session = aether_video_session_create() else {
      return error("The video session could not be created.")
    }
    self.session = session
    if root.startAccessingSecurityScopedResource() { self.root = root }
    #if os(iOS)
    do {
      let audio = AVAudioSession.sharedInstance()
      try audio.setCategory(.playback, mode: .moviePlayback)
      try audio.setActive(true)
      audioActive = true
    } catch let failure {
      close()
      return error(failure.localizedDescription)
    }
    #endif
    guard openFile(path, session: session) else {
      let failure = error()
      close()
      return failure
    }
    let currentProgress = UserDefaults.standard.dictionary(forKey: progressKey)?[path] as? NSNumber
    let state = aether_video_session_state(session)
    if let position = currentProgress?.int64Value ?? legacyPosition, position > resumeThreshold,
       position < state.duration_ms,
       state.seekable, state.duration_ms - position >= completionThreshold {
      if !aether_video_session_seek(session, position) && !openFile(path, session: session) {
        let failure = error()
        close()
        return failure
      }
    }
    if let metadata = aether_video_session_subtitle_tracks(session),
       let entries = try? JSONSerialization.jsonObject(with: Data(String(cString: metadata).utf8)) {
      subtitleTracks = entries as? [[String: Any]] ?? []
    }
    self.path = path
    if currentProgress == nil && legacyPosition != nil { saveProgress() }
    let texture = MediaTexture()
    self.texture = texture
    textureID = DispatchQueue.main.sync { registry.register(texture) }
    publishFrame()
    let now = DispatchTime.now().uptimeNanoseconds
    lastTick = now
    lastSave = now
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + .milliseconds(16), repeating: .milliseconds(16),
                   leeway: .milliseconds(3))
    timer.setEventHandler { [weak self] in self?.tick() }
    self.timer = timer
    timer.activate()
    return stateReply()
  }

  func close() {
    timer?.cancel()
    timer = nil
    saveProgress()
    aether_video_session_destroy(session)
    session = nil
    #if os(iOS)
    if audioActive {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      audioActive = false
    }
    #endif
    root?.stopAccessingSecurityScopedResource()
    root = nil
    path = nil
    if let textureID, let registry {
      DispatchQueue.main.sync { registry.unregisterTexture(textureID) }
    }
    textureID = nil
    texture = nil
    serial = nil
    width = 0
    height = 0
    foreground = true
    pausedByUser = false
    subtitleTracks = []
  }

  private func openFile(_ path: String, session: OpaquePointer) -> Bool {
    var opened = false
    let coordinator = NSFileCoordinator(filePresenter: nil)
    coordinator.coordinate(readingItemAt: URL(fileURLWithPath: path), options: [], error: nil) { url in
      opened = aether_video_session_open(session, url.path)
    }
    return opened
  }

  func stateReply() -> Any {
    guard let session, let textureID else { return error("No video is open.") }
    let state = aether_video_session_state(session)
    if state.status == AETHER_VIDEO_FAILED { return error() }
    let caption = aether_video_session_subtitle_text(session).map { String(cString: $0) } ?? ""
    return [
      "textureId": textureID, "width": width, "height": height, "position": state.position_ms,
      "duration": state.duration_ms, "seekable": state.seekable,
      "paused": state.status == AETHER_VIDEO_PAUSED, "ended": state.status == AETHER_VIDEO_ENDED,
      "rate": aether_video_session_rate(session),
      "subtitleTracks": subtitleTracks, "subtitleTrack": aether_video_session_selected_subtitle(session),
      "caption": caption
    ] as [String: Any]
  }

  func selectSubtitle(_ track: Int32) -> Any {
    _ = aether_video_session_select_subtitle(session, track)
    return stateReply()
  }

  func setPaused(_ paused: Bool) -> Any {
    pausedByUser = paused
    applyPauseState()
    if paused { saveProgress() }
    return stateReply()
  }

  func setForeground(_ active: Bool) -> Any {
    foreground = active
    applyPauseState()
    if !active { saveProgress() }
    return stateReply()
  }

  func setRate(_ rate: Double) -> Any {
    guard let session else { return error("No video is open.") }
    // Account for elapsed playback at the old rate before changing it.
    tick()
    guard aether_video_session_set_rate(session, rate) else {
      return error("The video playback speed could not be changed.")
    }
    return stateReply()
  }

  private func applyPauseState() {
    aether_video_session_set_paused(session, pausedByUser || !foreground)
    lastTick = DispatchTime.now().uptimeNanoseconds
  }

  func seek(_ position: Int64) -> Any {
    guard aether_video_session_seek(session, position) else { return error("The video could not seek.") }
    applyPauseState()
    publishFrame()
    saveProgress()
    return stateReply()
  }

  func forgetProgress(_ path: String) {
    // Completing or removing a video must take precedence over an old checkpoint.
    storeProgress(0, for: path)
  }

  private func tick() {
    guard let session else { return }
    let now = DispatchTime.now().uptimeNanoseconds
    let elapsed = (now - lastTick) / 1_000_000
    aether_video_session_tick(session, UInt32(min(elapsed, 250)))
    lastTick = elapsed > 250 ? now : lastTick + elapsed * 1_000_000
    publishFrame()
    if now - lastSave >= 5_000_000_000 {
      saveProgress()
      lastSave = now
    }
  }

  private func saveProgress() {
    guard let path, let session else { return }
    let state = aether_video_session_state(session)
    guard state.status != AETHER_VIDEO_FAILED else { return }
    if state.status == AETHER_VIDEO_ENDED ||
       (state.duration_ms > 0 && state.duration_ms - state.position_ms < completionThreshold) {
      forgetProgress(path)
    } else {
      storeProgress(state.position_ms, for: path)
    }
  }

  private func storeProgress(_ position: Int64, for path: String) {
    var progress = UserDefaults.standard.dictionary(forKey: progressKey) ?? [:]
    let value = NSNumber(value: position)
    guard (progress[path] as? NSNumber) != value else { return }
    progress[path] = value
    UserDefaults.standard.set(progress, forKey: progressKey)
  }

  private func publishFrame() {
    var frame = aether_video_frame()
    guard let texture, let textureID,
          let bytes = aether_video_session_frame(session, &frame),
          frame.serial != serial,
          texture.update(bytes, width: frame.width, height: frame.height, stride: frame.stride_bytes) else { return }
    serial = frame.serial
    width = frame.width
    height = frame.height
    DispatchQueue.main.async { [weak registry] in registry?.textureFrameAvailable(textureID) }
  }

  private func error(_ fallback: String = "The video could not be opened.") -> FlutterError {
    let message = aether_video_session_error(session).map { String(cString: $0) } ?? fallback
    return FlutterError(code: "video_playback_failed", message: message, details: nil)
  }
}

final class MediaTexture: NSObject, FlutterTexture {
  private let lock = NSLock()
  private var latest: CVPixelBuffer?
  private var pool: CVPixelBufferPool?
  private var size: (UInt32, UInt32)?

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    return latest.map(Unmanaged.passRetained)
  }

  func publish(_ pixels: CVPixelBuffer) {
    lock.lock()
    latest = pixels
    lock.unlock()
  }

  func update(_ bytes: UnsafePointer<UInt8>, width: UInt32, height: UInt32, stride: UInt32) -> Bool {
    update(width: width, height: height) { base, rowBytes in
      var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: bytes),
                                height: vImagePixelCount(height), width: vImagePixelCount(width),
                                rowBytes: Int(stride))
      var destination = vImage_Buffer(data: base, height: source.height, width: source.width, rowBytes: rowBytes)
      return vImagePermuteChannels_ARGB8888(&source, &destination, [2, 1, 0, 3], vImage_Flags(kvImageNoFlags))
          == kvImageNoError
    }
  }

  func update(width: UInt32, height: UInt32, copy: (UnsafeMutablePointer<UInt8>, Int) -> Bool) -> Bool {
    update(width: width, height: height, render: { pixels in
      guard CVPixelBufferLockBaseAddress(pixels, []) == kCVReturnSuccess else { return false }
      defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
      guard let base = CVPixelBufferGetBaseAddress(pixels)?.assumingMemoryBound(to: UInt8.self) else { return false }
      return copy(base, CVPixelBufferGetBytesPerRow(pixels))
    })
  }

  func update(width: UInt32, height: UInt32, render: (CVPixelBuffer) -> Bool) -> Bool {
    if size?.0 != width || size?.1 != height {
      let attributes = [
        kCVPixelBufferWidthKey: Int(width),
        kCVPixelBufferHeightKey: Int(height),
        kCVPixelBufferPixelFormatTypeKey: Int(kCVPixelFormatType_32BGRA),
        kCVPixelBufferIOSurfacePropertiesKey: [String: Any](),
        kCVPixelBufferMetalCompatibilityKey: true
      ] as [CFString: Any]
      let status = CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
      guard status == kCVReturnSuccess else { return false }
      size = (width, height)
    }
    guard let pool else { return false }
    let limit = [kCVPixelBufferPoolAllocationThresholdKey: 3] as CFDictionary
    var pixels: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, limit, &pixels) == kCVReturnSuccess,
          let pixels, render(pixels) else { return false }
    publish(pixels)
    return true
  }
}
