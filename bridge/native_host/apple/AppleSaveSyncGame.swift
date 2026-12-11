import Foundation
import CoreFoundation

/// Automatic sync uses the directory name and the same portable game flag as Godot.
struct AppleSaveSyncGame: Sendable {
    let directory: URL
    var name: String { directory.lastPathComponent }
    var saves: URL { directory.appendingPathComponent("savedata", isDirectory: true) }

    init?(_ location: URL, inside managedGames: URL) {
        let root = managedGames.standardizedFileURL.resolvingSymlinksInPath()
        let game = location.standardizedFileURL.resolvingSymlinksInPath()
        let gameName = game.lastPathComponent
        guard game.path.hasPrefix(root.path + "/"), !gameName.hasPrefix("."), !gameName.contains("\\"),
              (try? game.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        directory = game
    }

    func enabled() throws -> Bool {
        try access(writing: false) { _, _, saves in
            if let value = saves["icloud_auto_sync"] as? NSNumber,
               CFGetTypeID(value) == CFBooleanGetTypeID() {
                return value.boolValue
            }
            return false
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        try access(writing: true) { file, document, saves in
            var updated = document
            var fields = saves
            fields["icloud_auto_sync"] = enabled
            updated["saves"] = fields
            try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys])
                .write(to: file, options: .atomic)
        }
    }

    private func access<T>(writing: Bool,
                           _ operation: (URL, [String: Any], [String: Any]) throws -> T) throws -> T {
        // Cover writes coordinate on this same game directory.
        var outcome: Result<T, Error>?
        var coordinationError: NSError?
        let coordinator = NSFileCoordinator()
        func use(_ target: URL) {
            outcome = Result {
                let file = target.appendingPathComponent("aether_config.json")
                let document = try Self.readConfig(file)
                guard let saves = (document["saves"] ?? [:]) as? [String: Any] else {
                    throw AetherSaveSyncStore.failure("Invalid save settings in aether_config.json.")
                }
                return try operation(file, document, saves)
            }
        }
        if writing {
            coordinator.coordinate(writingItemAt: directory, options: [], error: &coordinationError, byAccessor: use)
        } else {
            coordinator.coordinate(readingItemAt: directory, options: [], error: &coordinationError, byAccessor: use)
        }
        if let outcome { return try outcome.get() }
        if let coordinationError { throw coordinationError }
        throw AetherSaveSyncStore.failure("Could not access the game’s sync settings.")
    }

    private static func readConfig(_ file: URL) throws -> [String: Any] {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return [:]
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let length = attributes[.size] as? NSNumber, length.int64Value <= 1024 * 1024,
              let document = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              document["rendering"] == nil || document["rendering"] is [String: Any] else {
            throw AetherSaveSyncStore.failure("Invalid aether_config.json.")
        }
        return document
    }
}
