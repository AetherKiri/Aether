import CoreVideo
import FlutterMacOS
import Foundation
import Metal

private final class Registry: NSObject, FlutterTextureRegistry {
  private var texture: FlutterTexture?
  private var first: Data?
  private(set) var animated = false
  private(set) var registrations = 0
  private(set) var releases = 0

  func register(_ texture: FlutterTexture) -> Int64 {
    self.texture = texture
    registrations += 1
    return Int64(registrations)
  }

  func textureFrameAvailable(_ textureId: Int64) {
    guard textureId == Int64(registrations), !animated,
          let pixels = texture?.copyPixelBuffer()?.takeRetainedValue(),
          CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return }
    defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
    if let base = CVPixelBufferGetBaseAddress(pixels) {
      let stride = CVPixelBufferGetBytesPerRow(pixels)
      let rowBytes = CVPixelBufferGetWidth(pixels) * 4
      var bytes = Data()
      for row in 0..<CVPixelBufferGetHeight(pixels) {
        let scanline = base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self)
        bytes.append(scanline, count: rowBytes)
      }
      if let first { animated = bytes != first } else { first = bytes }
    }
  }

  func unregisterTexture(_ textureId: Int64) {
    texture = nil
    releases += 1
  }
}

private func require(_ check: @autoclosure () -> Bool, _ message: String) {
  if !check() {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
  }
}

@main struct AppleFlashContract {
  static func main() {
    require(CommandLine.arguments.count == 3, "Provide the Ruffle fixtures and a scratch directory")
    if MTLCreateSystemDefaultDevice() == nil {
      print("No Metal device available for the Flash playback contract")
      exit(77)
    }
    let fixtures = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let movie = root.appendingPathComponent("Animation.swf")
    let saveMovie = root.appendingPathComponent("Storage.swf")
    let files = FileManager.default
    do {
      try files.copyItem(at: fixtures.appendingPathComponent("from_shumway/timeline/timeline_loop/test.swf"), to: movie)
      try files.copyItem(at: fixtures.appendingPathComponent("avm1/shared_object/test.swf"), to: saveMovie)
    } catch {
      require(false, "Could not prepare Flash fixtures: \(error)")
    }

    let registry = Registry()
    let flash = FlashPlayback(registry: registry)
    DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(15)) {
      require(false, "Timed out waiting for the Flash playback worker")
    }
    flash.post {
      let response = flash.open(movie.path, from: root)
      let texture = (response as? [String: Any])?["textureId"] as? Int64
      require(texture == 1, "Open the actual Ruffle movie and register its Flutter texture: \(response)")
    }
    func checkAnimation() {
      if !registry.animated {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50)) { checkAnimation() }
        return
      }
      flash.post {
        require((flash.setPaused(true) as? [String: Any])?["paused"] as? Bool == true, "Pause the native Flash worker")
        flash.close()
        let response = flash.open(saveMovie.path, from: root)
        require((response as? [String: Any])?["textureId"] as? Int64 == 2,
                "Reopen with a fresh texture: \(response)")
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) {
          flash.post {
            flash.close()
            DispatchQueue.main.async {
              let bank = root.appendingPathComponent("savedata/flash", isDirectory: true)
              let entries = files.enumerator(at: bank, includingPropertiesForKeys: nil)
              let saved = entries?.contains { ($0 as? URL)?.lastPathComponent == "object.sol" } == true
              require(saved, "Save a SharedObject to the Godot-compatible bank")
              require(registry.releases == 2, "Unregister each Flutter texture when closing")
              exit(0)
            }
          }
        }
      }
    }
    checkAnimation()
    dispatchMain()
  }
}
