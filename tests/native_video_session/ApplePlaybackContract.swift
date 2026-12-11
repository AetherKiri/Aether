import CoreVideo
import Foundation
import FlutterMacOS

private final class TextureRegistry: NSObject, FlutterTextureRegistry {
  private var texture: FlutterTexture?
  private var firstPixel: [UInt8]?
  private(set) var releases = 0

  func register(_ texture: FlutterTexture) -> Int64 {
    self.texture = texture
    return Int64(releases + 1)
  }

  func textureFrameAvailable(_ textureId: Int64) {
    guard firstPixel == nil, let frame = texture?.copyPixelBuffer()?.takeRetainedValue(),
          CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess else { return }
    if let bytes = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) {
      firstPixel = Array(UnsafeBufferPointer(start: bytes, count: 4))
    }
    CVPixelBufferUnlockBaseAddress(frame, .readOnly)
  }

  func unregisterTexture(_ textureId: Int64) {
    texture = nil
    releases += 1
  }

  func check() {
    expect(firstPixel == [0, 0, 240, 255], "deliver the decoded BGRA pixels to Flutter")
    expect(releases == 3, "release one Flutter texture per closed session")
  }
}

private func expect(_ condition: @autoclosure () -> Bool, _ error: String) {
  if !condition() {
    FileHandle.standardError.write(Data((error + "\n").utf8))
    exit(1)
  }
}

@main struct ApplePlaybackContract {
  static func main() throws {
    expect(CommandLine.arguments.count == 2, "provide the generated video fixture")
    let file = URL(fileURLWithPath: CommandLine.arguments[1])
    let sidecar = file.deletingPathExtension().appendingPathExtension("srt")
    try "1\n00:00:03,000 --> 00:00:09,000\nmacOS subtitle\n".write(to: sidecar, atomically: true, encoding: .utf8)
    let queue = DispatchQueue(label: "aether.video.test")
    let registry = TextureRegistry()
    let playback = VideoPlayback(queue: queue, registry: registry)
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(10)) {
      expect(false, "video playback test timed out")
    }
    queue.async {
      let opened = playback.open(file.path, from: file) as? [String: Any]
      expect(opened?["textureId"] as? Int64 == 1 && opened?["width"] as? UInt32 == 64,
             "register the native texture with its initial frame")
      let tracks = opened?["subtitleTracks"] as? [[String: Any]]
      expect(tracks?.first?["name"] as? String == sidecar.lastPathComponent &&
             opened?["subtitleTrack"] as? Int32 == 1, "expose the default sidecar through the Apple adapter")
      func isPaused(_ state: Any) -> Bool? {
        (state as? [String: Any])?["paused"] as? Bool
      }
      expect(isPaused(playback.setForeground(false)) == true, "pause when focus is lost")
      expect(isPaused(playback.setForeground(true)) == false, "resume when focus returns")
      _ = playback.setPaused(true)
      _ = playback.setForeground(false)
      expect(isPaused(playback.setForeground(true)) == true, "honor a manual pause across focus changes")
      _ = playback.seek(4_000)
      let subtitleDeadline = DispatchTime.now() + .seconds(2)
      while let state = playback.stateReply() as? [String: Any], state["caption"] as? String != "macOS subtitle" {
        expect(DispatchTime.now() < subtitleDeadline, "display the sidecar after seeking")
        Thread.sleep(forTimeInterval: 0.01)
      }
      let disabled = playback.selectSubtitle(0) as? [String: Any]
      expect(disabled?["caption"] as? String == "", "clear the caption when subtitles are off")
      playback.close()
      let resumed = playback.open(file.path, from: file) as? [String: Any]
      expect(resumed?["position"] as? Int64 == 4_000, "open at the stored resume position")
      expect(!playback.matches(NSNumber(value: 1)) && playback.matches(NSNumber(value: 2)),
             "identify the current session when a previous route closes")
      _ = playback.setPaused(true)
      _ = playback.seek(20_000)
      playback.close()
      let restarted = playback.open(file.path, from: file) as? [String: Any]
      expect(restarted?["position"] as? Int64 == 0, "clear resume within 15 seconds of the end")
      playback.close()
      playback.forgetProgress(file.path)
      DispatchQueue.main.async {
        registry.check()
        exit(0)
      }
    }
    dispatchMain()
  }
}
