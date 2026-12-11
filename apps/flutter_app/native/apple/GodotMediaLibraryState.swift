import Foundation
import CoreFoundation
import Darwin

struct GodotMediaLibraryBackup: Codable {
  var video: GodotMediaLibraryState?
  var flash: GodotMediaLibraryState?
}

struct GodotMediaLibraryState: Codable {
  let sources: [String]
  let hidden: [String: Int64]
  let progress: [String: Int64]

  static func read(from root: URL, flash: Bool) -> Self? {
    read(flash: flash) { name in json(at: root.appendingPathComponent(name)) }
  }

  static func readBackup(from url: URL) -> GodotMediaLibraryBackup? {
    guard let backup = json(at: url, maxBytes: 32 * 1_024 * 1_024) as? NSDictionary,
          backup["format"] as? String == "aether.godot-media",
          number(backup["version"]) == 1,
          let records = backup["records"] as? NSDictionary else { return nil }
    let video = read(flash: false) { records[$0] }
    let flash = read(flash: true) { records[$0] }
    guard video != nil || flash != nil else { return nil }
    return GodotMediaLibraryBackup(video: video, flash: flash)
  }

  private static func json(at url: URL, maxBytes: Int? = nil) -> Any? {
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard descriptor >= 0 else { return nil }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
    let data: Data
    if let maxBytes {
      guard info.st_size <= maxBytes, let bytes = try? file.read(upToCount: maxBytes + 1),
            bytes.count <= maxBytes else { return nil }
      data = bytes
    } else {
      guard let bytes = try? file.readToEnd() else { return nil }
      data = bytes
    }
    return try? JSONSerialization.jsonObject(with: data)
  }

  private static func read(flash: Bool, json: (String) -> Any?) -> Self? {
    let rows = json(flash ? "aether_flash.json" : "aetherkiri_videos.json") as? [Any]
    let removals = json(flash ? "aether_flash_hidden.json" : "aetherkiri_hidden_videos.json") as? NSDictionary
    let positions = flash ? nil : json("aetherkiri_video_progress.json") as? NSDictionary
    guard rows != nil || removals != nil || positions != nil else { return nil }

    return Self(
      sources: (rows ?? []).compactMap { row in
        guard let path = (row as? [String: Any])?["path"] as? String else { return nil }
        return absolutePath(path)
      },
      hidden: paths(removals ?? [:]) { value in
        guard let time = number(value), time >= 0, time.rounded(.down) == time,
              time < Double(Int64.max) else { return nil }
        return Int64(time)
      },
      progress: paths(positions ?? [:]) { value in
        guard let data = value as? [String: Any], let time = number(data["position"]),
              time > 2, time < Double(Int64.max) / 1_000 else { return nil }
        let milliseconds = (time * 1_000).rounded(.down)
        return milliseconds < Double(Int64.max) ? Int64(milliseconds) : nil
      }
    )
  }

  static func absolutePath(_ path: String) -> String? {
    guard path.hasPrefix("/"), !path.utf8.contains(0),
          !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
      return nil
    }
    let normalized = URL(fileURLWithPath: path).standardizedFileURL.path
    return normalized.hasPrefix("/private/var/") ? String(normalized.dropFirst(8)) : normalized
  }

  // Old Godot versions used the original iOS container's absolute path.
  // Only the two managed media directories have a meaning after relocation.
  static func relocatedPath(_ path: String, to root: URL) -> String? {
    let prefix = "/var/mobile/Containers/Data/Application/"
    guard path.hasPrefix(prefix) else { return nil }
    let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count > 3, UUID(uuidString: String(parts[0])) != nil,
          parts[1] == "Documents", parts[2] == root.lastPathComponent,
          parts.dropFirst(3).allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
      return nil
    }
    return absolutePath(root.path + "/" + parts.dropFirst(3).joined(separator: "/"))
  }

  static func relativePath(_ path: String, under root: String) -> String? {
    if path == root { return "" }
    let prefix = root.hasSuffix("/") ? root : root + "/"
    return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
  }

  private static func number(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          number.doubleValue.isFinite else { return nil }
    return number.doubleValue
  }

  private static func paths(
    _ dictionary: NSDictionary, value: (Any) -> Int64?
  ) -> [String: Int64] {
    var ambiguous = Set<String>()
    var entries: [String: Int64] = [:]
    for (original, data) in dictionary {
      guard let string = original as? String, let path = absolutePath(string),
            let new = value(data), !ambiguous.contains(path) else {
        continue
      }
      if let previous = entries[path], previous != new {
        entries.removeValue(forKey: path)
        ambiguous.insert(path)
      } else {
        entries[path] = new
      }
    }
    return entries
  }
}
