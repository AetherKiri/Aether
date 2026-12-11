import Foundation
import CoreFoundation

/// Automatic sync uses the same portable game preferences as Godot.
struct AppleSaveSyncGame: Equatable, Sendable {
    let directory: URL
    let saves: URL
    let bank: String
    var name: String { directory.lastPathComponent }

    init?(_ location: URL, inside managedGames: URL) {
        let root = managedGames.standardizedFileURL.resolvingSymlinksInPath()
        let game = location.standardizedFileURL.resolvingSymlinksInPath()
        let name = game.lastPathComponent
        guard game.path.hasPrefix(root.path + "/"), !name.hasPrefix("."), !name.contains("\\"),
              (try? game.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
        self.init(directory: game, saves: game.appendingPathComponent("savedata", isDirectory: true),
                  bank: "savedata")
    }

    private init(directory: URL, saves: URL, bank: String) {
        self.directory = directory
        self.saves = saves
        self.bank = bank
    }

    func routed(savePath: String, gameName: String, bank: String) -> Self? {
        guard gameName == name, savePath.hasPrefix("/"), !bank.isEmpty else { return nil }
        let path = URL(fileURLWithPath: savePath, isDirectory: true).standardizedFileURL
        guard path.deletingLastPathComponent().resolvingSymlinksInPath().path == directory.path else { return nil }
        return Self(directory: directory, saves: directory.appendingPathComponent(path.lastPathComponent, isDirectory: true),
                    bank: bank)
    }

    func enabled(validateBankPreferences: Bool = false) throws -> Bool {
        try access(writing: false) { _, _, saves in
            if validateBankPreferences { _ = try Self.bankPreferences(saves) }
            let value = bank == "savedata" ? saves["icloud_auto_sync"]
                : (saves["icloud_auto_sync_banks"] as? [String: Any])?[bank]
            return Self.boolean(value) ?? false
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        try access(writing: true) { file, document, saves in
            var updated = document
            var fields = saves
            var banks = try Self.bankPreferences(saves)
            if bank == "savedata" {
                fields["icloud_auto_sync"] = enabled
            } else {
                banks[bank] = enabled
                fields["icloud_auto_sync_banks"] = banks
            }
            updated["saves"] = fields
            try JSONSerialization.data(withJSONObject: updated, options: [.prettyPrinted, .sortedKeys])
                .write(to: file, options: .atomic)
        }
    }

    private static func bankPreferences(_ saves: [String: Any]) throws -> [String: Any] {
        guard let banks = (saves["icloud_auto_sync_banks"] ?? [:]) as? [String: Any],
              banks.values.allSatisfy({ boolean($0) != nil }) else {
            throw AetherSaveSyncStore.failure("Invalid automatic save sync banks in aether_config.json.")
        }
        return banks
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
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
