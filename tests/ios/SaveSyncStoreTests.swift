import Foundation

@main struct SaveSyncStoreTests {
    static func check(_ value: Bool) { precondition(value) }

    static func checkRealLiveBank(in root: URL) throws {
        let fm = FileManager.default
        let games = root.appendingPathComponent("local/Games", isDirectory: true)
        let container = root.appendingPathComponent("cloud", isDirectory: true)
        let game = games.appendingPathComponent("RealLive", isDirectory: true)
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        let legacy = try AetherSaveSyncStore.Bank(path: game.appendingPathComponent("savedata").path,
                                                game: "RealLive", gamesDirectory: games)
        let legacyRemote = legacy.remote(in: container)
        check(legacyRemote.path == container.appendingPathComponent("Documents/Games/RealLive/savedata").path)
        try fm.createDirectory(at: legacyRemote, withIntermediateDirectories: true)
        try Data([1]).write(to: legacyRemote.appendingPathComponent("old-slot"))
        let legacyPrevious = game.appendingPathComponent("Save Sync Previous", isDirectory: true)
        try fm.createDirectory(at: legacyPrevious, withIntermediateDirectories: true)
        try Data([2]).write(to: legacyPrevious.appendingPathComponent("old-slot"))
        let legacyIncoming = game.appendingPathComponent("Save Sync Incoming-" + UUID().uuidString)
        try fm.createDirectory(at: legacyIncoming, withIntermediateDirectories: true)

        let bank = try AetherSaveSyncStore.Bank(path: game.appendingPathComponent("savedata_rs").path,
                                              game: "RealLive", gamesDirectory: games)
        let local = bank.local
        let remote = bank.remote(in: container)
        check(remote.path == container.appendingPathComponent("Documents/Games/RealLive/savedata_rs").path)
        try AetherSaveSyncStore.recoverLocal(local)
        check(!fm.fileExists(atPath: local.path))
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        let slot = local.appendingPathComponent("save000.sav")
        try Data([3]).write(to: slot)
        _ = try AetherSaveSyncStore.upload(from: local, to: remote, previous: nil)
        try check(Data(contentsOf: remote.appendingPathComponent(slot.lastPathComponent)) == Data([3]))
        try Data([4]).write(to: slot)
        try AetherSaveSyncStore.replaceLocal(from: remote, to: local)
        try check(Data(contentsOf: slot) == Data([3]))
        try check(Data(contentsOf: legacyRemote.appendingPathComponent("old-slot")) == Data([1]))
        try check(Data(contentsOf: legacyPrevious.appendingPathComponent("old-slot")) == Data([2]))
        check(fm.fileExists(atPath: legacyIncoming.path))

        let previous = game.appendingPathComponent("Save Sync Previous-savedata_rs", isDirectory: true)
        try fm.moveItem(at: local, to: previous)
        try AetherSaveSyncStore.recoverLocal(local)
        try check(Data(contentsOf: slot) == Data([3]))
        check(!fm.fileExists(atPath: previous.path))
        try AetherSaveSyncStore.recoverLocal(legacy.local)
        try check(Data(contentsOf: legacy.local.appendingPathComponent("old-slot")) == Data([2]))
    }

    static func checkLucaBank(in root: URL) throws {
        let fm = FileManager.default
        let games = root.appendingPathComponent("local/Games", isDirectory: true)
        let game = games.appendingPathComponent("Story", isDirectory: true)
        let saves = game.appendingPathComponent("savedata", isDirectory: true)
        let cloud = root.appendingPathComponent("cloud", isDirectory: true)
        let original = cloud.appendingPathComponent("Documents/Games/Story/savedata", isDirectory: true)
        try fm.createDirectory(at: game, withIntermediateDirectories: true)
        let bank = try AetherSaveSyncStore.Bank(path: saves.appendingPathComponent("luca").path,
                                              game: "Story", gamesDirectory: games)
        let remote = bank.remote(in: cloud)
        check(remote.path == original.appendingPathComponent("luca").path)
        let files = ["data001.dat", "data001.info", "data001.thm"]
        for folder in [saves, original] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            for file in files { try Data([7]).write(to: folder.appendingPathComponent(file)) }
        }
        let slot = bank.local.appendingPathComponent("123/slot")
        try fm.createDirectory(at: slot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1]).write(to: slot)
        _ = try AetherSaveSyncStore.upload(from: bank.local, to: remote, previous: nil)
        try check(Data(contentsOf: remote.appendingPathComponent("123/slot")) == Data([1]))
        try Data([2]).write(to: slot)
        try AetherSaveSyncStore.replaceLocal(from: remote, to: bank.local)
        try check(Data(contentsOf: slot) == Data([1]))
        for folder in [saves, original] {
            for file in files { try check(Data(contentsOf: folder.appendingPathComponent(file)) == Data([7])) }
        }

        let other = games.appendingPathComponent("Other", isDirectory: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: other.appendingPathComponent("savedata"), withDestinationURL: saves)
        let alias = games.appendingPathComponent("Alias/savedata", isDirectory: true)
        try fm.createDirectory(at: alias, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias.appendingPathComponent("luca"), withDestinationURL: bank.local)
        for invalid in ["Story/luca", "Story/savedata/other", "savedata/luca", "Other/savedata/luca", "Alias/savedata/luca"] {
            do {
                _ = try AetherSaveSyncStore.Bank(path: games.appendingPathComponent(invalid).path,
                                                game: "Story", gamesDirectory: games)
                preconditionFailure("Accepted invalid nested save bank")
            } catch { check((error as NSError).domain == "AetherSaveSync") }
        }
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AetherSaveSyncTests-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let local = root.appendingPathComponent("local/Games/游戏/savedata")
        let remote = root.appendingPathComponent("aether/Games/游戏/savedata")
        let other = root.appendingPathComponent("aether/Games/another/savedata")
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data([99]).write(to: other.appendingPathComponent("slot"))
        try Data([1,2,3]).write(to: local.appendingPathComponent("slot"))
        var uploaded = try AetherSaveSyncStore.upload(from: local, to: remote, previous: nil)
        let unchanged = try remote.appendingPathComponent("slot").resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        _ = try AetherSaveSyncStore.upload(from: local, to: remote, previous: uploaded)
        let still = try remote.appendingPathComponent("slot").resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        precondition(String(describing: unchanged) == String(describing: still), "Unchanged cloud files must not be replaced")
        try Data([4,5,6,7]).write(to: local.appendingPathComponent("slot"))
        try fm.createDirectory(at: local.appendingPathComponent("nested"), withIntermediateDirectories: true)
        try Data([8]).write(to: local.appendingPathComponent("nested/new"))
        uploaded = try AetherSaveSyncStore.upload(from: local, to: remote, previous: uploaded)
        try check(Data(contentsOf: remote.appendingPathComponent("slot")) == Data([4,5,6,7]))
        try fm.removeItem(at: local.appendingPathComponent("slot"))
        _ = try AetherSaveSyncStore.upload(from: local, to: remote, previous: uploaded)
        precondition(!fm.fileExists(atPath: remote.appendingPathComponent("slot").path))
        try Data([33]).write(to: local.appendingPathComponent("local-only"))
        try AetherSaveSyncStore.replaceLocal(from: remote, to: local)
        precondition(!fm.fileExists(atPath: local.appendingPathComponent("local-only").path))
        try check(Data(contentsOf: local.appendingPathComponent("nested/new")) == Data([8]))
        try check(Data(contentsOf: other.appendingPathComponent("slot")) == Data([99]))
        let link = local.appendingPathComponent("escape")
        try fm.createSymbolicLink(at: link, withDestinationURL: other)
        do { _ = try AetherSaveSyncStore.upload(from: local, to: remote, previous: nil); preconditionFailure("Link accepted") }
        catch { precondition((error as NSError).domain == "AetherSaveSync") }
        try fm.removeItem(at: link)
        let missing = root.appendingPathComponent("missing/savedata")
        do { _ = try AetherSaveSyncStore.upload(from: missing, to: remote, previous: uploaded); preconditionFailure("Missing saves must not erase the cloud") }
        catch { precondition((error as NSError).domain == "AetherSaveSync") }
        try check(Data(contentsOf: remote.appendingPathComponent("nested/new")) == Data([8]))
        let parent = local.deletingLastPathComponent()
        let abandoned = parent.appendingPathComponent("Save Sync Incoming-" + UUID().uuidString)
        try fm.createDirectory(at: abandoned, withIntermediateDirectories: true)
        try Data([1]).write(to: abandoned.appendingPathComponent("partial"))
        try fm.moveItem(at: local, to: parent.appendingPathComponent("Save Sync Previous"))
        try AetherSaveSyncStore.recoverLocal(local)
        try AetherSaveSyncStore.replaceLocal(from: remote, to: local)
        check(!fm.fileExists(atPath: abandoned.path))
        try check(fm.contentsOfDirectory(atPath: local.deletingLastPathComponent().path) == ["savedata"])
        try checkRealLiveBank(in: root.appendingPathComponent("RealLiveTests"))
        try checkLucaBank(in: root.appendingPathComponent("LucaTests"))
        let siglusGame = root.appendingPathComponent("local/Games/CLANNAD")
        for name in ["savedata_zh", "save_chs"] {
            let bank = try AetherSaveSyncStore.Bank(path: siglusGame.appendingPathComponent(name).path,
                                                  game: "CLANNAD", gamesDirectory: siglusGame.deletingLastPathComponent())
            check(bank.remote(in: root).path == root.appendingPathComponent("Documents/Games/CLANNAD/\(name)").path)
        }
        print("SAVE_SYNC_STORE_OK: upload, unchanged files, nested saves, deletions, replace, game isolation, links, cleanup, RealLive bank")
    }
}
