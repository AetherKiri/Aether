import Foundation

private final class SyncEvents: @unchecked Sendable {
    private let lock = NSLock()
    private let available = DispatchSemaphore(value: 0)
    private var events = [AetherCloudSaveSync.Event]()

    func record(_ event: AetherCloudSaveSync.Event) {
        lock.lock()
        events.append(event)
        lock.unlock()
        available.signal()
    }

    func next() -> AetherCloudSaveSync.Event {
        precondition(available.wait(timeout: .now() + 5) == .success, "No save sync callback")
        lock.lock()
        defer { lock.unlock() }
        return events.removeFirst()
    }
}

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

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("AetherSaveSyncTests-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let local = root.appendingPathComponent("local/Games/游戏/savedata")
        let remote = root.appendingPathComponent("aether/Games/游戏/savedata")
        let other = root.appendingPathComponent("aether/Games/another/savedata")
        try check(!AetherSaveSyncStore.cloudBankExists(remote))
        try fm.createDirectory(at: local, withIntermediateDirectories: true)
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        try Data([99]).write(to: other.appendingPathComponent("slot"))
        try Data([1,2,3]).write(to: local.appendingPathComponent("slot"))
        var uploaded = try AetherSaveSyncStore.upload(from: local, to: remote, previous: nil)
        try check(AetherSaveSyncStore.cloudBankExists(remote))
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
        let siglusGame = root.appendingPathComponent("local/Games/CLANNAD")
        for name in ["savedata_zh", "save_chs"] {
            let bank = try AetherSaveSyncStore.Bank(path: siglusGame.appendingPathComponent(name).path,
                                                  game: "CLANNAD", gamesDirectory: siglusGame.deletingLastPathComponent())
            check(bank.remote(in: root).path == root.appendingPathComponent("Documents/Games/CLANNAD/\(name)").path)
        }

        let invalidBank = root.appendingPathComponent("not-a-directory")
        try Data([5]).write(to: invalidBank)
        do { _ = try AetherSaveSyncStore.cloudBankExists(invalidBank); preconditionFailure("File accepted as a cloud bank") }
        catch { precondition((error as NSError).domain == "AetherSaveSync") }
        let linkedBank = root.appendingPathComponent("linked-bank")
        try fm.createSymbolicLink(at: linkedBank, withDestinationURL: other)
        do { _ = try AetherSaveSyncStore.upload(from: local, to: linkedBank, previous: nil); preconditionFailure("Linked cloud bank accepted") }
        catch { precondition((error as NSError).domain == "AetherSaveSync") }
        let deletedBank = root.appendingPathComponent("deleted-bank")
        do { _ = try AetherSaveSyncStore.upload(from: local, to: deletedBank, previous: uploaded); preconditionFailure("Deleted cloud bank recreated") }
        catch { precondition((error as NSError).domain == "AetherSaveSync") }
        check(!fm.fileExists(atPath: deletedBank.path))
        let danglingBank = root.appendingPathComponent("dangling-bank")
        try fm.createSymbolicLink(at: danglingBank, withDestinationURL: deletedBank)
        do { _ = try AetherSaveSyncStore.cloudBankExists(danglingBank); preconditionFailure("Dangling cloud link accepted") }
        catch { precondition((error as NSError).domain == "AetherSaveSync") }
        try check(Data(contentsOf: other.appendingPathComponent("slot")) == Data([99]))

        try verifyCommandResults()
        try verifyManagedGameSync(in: root)
        try verifyArtemisBanks(in: root)
        try verifyVisualArtsBanks(in: root)
        print("SAVE_SYNC_STORE_OK: upload, unchanged files, nested saves, deletions, replace, game isolation, invalid banks, recovery")
    }

    static func verifyManagedGameSync(in root: URL) throws {
        let fm = FileManager.default
        let managed = root.appendingPathComponent("Preview/Games")
        let location = managed.appendingPathComponent("Test Game")
        let cloud = root.appendingPathComponent("Test Container")
        let remote = cloud.appendingPathComponent("Documents/Games/Test Game/savedata")
        try fm.createDirectory(at: location, withIntermediateDirectories: true)
        try fm.createDirectory(at: remote, withIntermediateDirectories: true)
        guard let game = AppleSaveSyncGame(location, inside: managed) else {
            preconditionFailure("Managed game is not eligible")
        }
        check(AppleSaveSyncGame(managed, inside: managed) == nil)
        check(AppleSaveSyncGame(remote, inside: managed) == nil)
        try check(!game.enabled())
        let config = location.appendingPathComponent("aether_config.json")
        try Data(#"{"cover":{"path":"cover.png"},"saves":{"other":true}}"#.utf8).write(to: config)
        try fm.createDirectory(at: game.saves, withIntermediateDirectories: true)
        let localSlot = game.saves.appendingPathComponent("slot")
        let cloudSlot = remote.appendingPathComponent("slot")
        try Data([1]).write(to: localSlot)
        try Data([2]).write(to: cloudSlot)

        let sync = AetherCloudSaveSync(identity: { "test-account" as NSString }, cloudContainer: { cloud })
        let events = SyncEvents()
        check(sync.begin(.enable, path: game.saves.path, game: game.name, commitEnable: {
            throw AetherSaveSyncStore.failure("Injected config write failure")
        }) { events.record($0) })
        check(events.next().status == .error)
        try check(Data(contentsOf: localSlot) == Data([1]))
        try check(!game.enabled())

        let cancelled = AppleSaveSyncCancellation()
        cancelled.cancel()
        check(sync.begin(.start, path: game.saves.path, game: game.name, cancellation: cancelled) { events.record($0) })
        check(events.next().status == .error)
        try check(Data(contentsOf: localSlot) == Data([1]))

        check(sync.begin(.enable, path: game.saves.path, game: game.name,
                         commitEnable: { try game.setEnabled(true) }) { events.record($0) })
        let enabled = events.next()
        check(enabled.status == .ready && enabled.downloaded == true)
        try check(game.enabled())
        try check(Data(contentsOf: localSlot) == Data([2]))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any]
        check((json?["cover"] as? [String: String])?["path"] == "cover.png")
        check((json?["saves"] as? [String: Bool])?["other"] == true)

        check(sync.begin(.start, path: game.saves.path, game: game.name) { events.record($0) })
        check(events.next().status == .ready)
        try Data([3, 3]).write(to: localSlot)
        check(sync.begin(.flush) { events.record($0) })
        check(events.next().status == .flushed)
        try check(Data(contentsOf: cloudSlot) == Data([3, 3]))
        try Data([4, 4, 4]).write(to: localSlot)
        check(sync.begin(.stop) { events.record($0) })
        check(events.next().status == .stopped)
        try check(Data(contentsOf: cloudSlot) == Data([4, 4, 4]))
        try game.setEnabled(false)
        try check(!game.enabled())

        let freshLocation = managed.appendingPathComponent("First Upload")
        try fm.createDirectory(at: freshLocation, withIntermediateDirectories: false)
        guard let fresh = AppleSaveSyncGame(freshLocation, inside: managed) else {
            preconditionFailure("Second managed game is not eligible")
        }
        try fm.createDirectory(at: fresh.saves, withIntermediateDirectories: false)
        try Data([5]).write(to: fresh.saves.appendingPathComponent("slot"))
        check(sync.begin(.enable, path: fresh.saves.path, game: fresh.name,
                         commitEnable: { try fresh.setEnabled(true) }) { events.record($0) })
        let initialized = events.next()
        check(initialized.status == .ready && initialized.downloaded == false)
        try check(fresh.enabled())
        let firstUpload = cloud.appendingPathComponent("Documents/Games/First Upload/savedata/slot")
        try check(Data(contentsOf: firstUpload) == Data([5]))
        try check(Data(contentsOf: cloudSlot) == Data([4, 4, 4]))
        print("SAVE_SYNC_MANAGED_GAME_OK: config, rollback, cancellation, start, flush, stop and first upload")
    }

    static func verifyVisualArtsBanks(in root: URL) throws {
        let fm = FileManager.default
        let managed = root.appendingPathComponent("VisualArts/Games")
        let game = managed.appendingPathComponent("Story")
        let cloud = root.appendingPathComponent("VisualArts Cloud")
        let cloudGame = cloud.appendingPathComponent("Documents/Games/Story")
        let legacyLocal = game.appendingPathComponent("Save Sync Previous")
        let legacyCloud = cloudGame.appendingPathComponent("savedata")
        for bank in [legacyLocal, legacyCloud] {
            try fm.createDirectory(at: bank, withIntermediateDirectories: true)
            try Data([99]).write(to: bank.appendingPathComponent("control"))
        }
        let sync = AetherCloudSaveSync(identity: { "visualarts-test" as NSString }, cloudContainer: { cloud },
                                       managedGames: managed)
        let events = SyncEvents()
        let banks = ["savedata_rs", "savedata_zh", "save_chs"]
        for (index, bank) in banks.enumerated() {
            let local = game.appendingPathComponent(bank)
            let previous = game.appendingPathComponent("Save Sync Previous-\(bank)")
            let remote = cloudGame.appendingPathComponent(bank)
            let expected = Data([UInt8(index)])
            try fm.createDirectory(at: previous, withIntermediateDirectories: true)
            try expected.write(to: previous.appendingPathComponent("slot"))
            // Interrupted downloads for neighboring banks are kept separate.
            let interrupted = game.appendingPathComponent("Save Sync Incoming-\(banks[(index + 1) % banks.count])-\(UUID())")
            try fm.createDirectory(at: interrupted, withIntermediateDirectories: true)
            check(sync.begin(.start, path: local.path, game: "Story", bank: bank) { events.record($0) })
            let uploaded = events.next()
            check(uploaded.status == .ready && uploaded.downloaded == false)
            try check(Data(contentsOf: remote.appendingPathComponent("slot")) == expected)
            check(!fm.fileExists(atPath: previous.path))
            check(fm.fileExists(atPath: interrupted.path))
            check(sync.begin(.stop) { events.record($0) })
            check(events.next().status == .stopped)
            try fm.removeItem(at: local)
            check(sync.begin(.start, path: local.path, game: "Story", bank: bank) { events.record($0) })
            let downloaded = events.next()
            check(downloaded.status == .ready && downloaded.downloaded == true)
            try check(Data(contentsOf: local.appendingPathComponent("slot")) == expected)
            check(sync.begin(.stop) { events.record($0) })
            check(events.next().status == .stopped)
            check(sync.begin(.start, path: local.path, game: "Story", bank: banks[(index + 1) % banks.count]) { events.record($0) })
            check(events.next().status == .error)
        }
        for bank in [legacyLocal, legacyCloud] {
            try check(Data(contentsOf: bank.appendingPathComponent("control")) == Data([99]))
        }
        print("SAVE_SYNC_VISUALARTS_BANKS_OK: isolated previous banks, upload, download, stop and mismatched bank rejection")
    }

    static func verifyArtemisBanks(in root: URL) throws {
        let fm = FileManager.default
        let managed = root.appendingPathComponent("Scoped/Games")
        let game = managed.appendingPathComponent("Mixed Game")
        let cloud = root.appendingPathComponent("Scoped Container")
        let cloudGame = cloud.appendingPathComponent("Documents/Games/Mixed Game")
        let legacy = cloudGame.appendingPathComponent("savedata")
        let dedicated = cloudGame.appendingPathComponent("artemis-saves")
        let local = game.appendingPathComponent("Save")
        let previous = game.appendingPathComponent("Save Sync Previous")
        func seed(_ directory: URL, _ name: String, _ bytes: [UInt8]) throws {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(bytes).write(to: directory.appendingPathComponent(name))
        }
        func contents(_ directory: URL, _ name: String) throws -> Data {
            try Data(contentsOf: directory.appendingPathComponent(name))
        }

        try seed(legacy, "slot", [1])
        try seed(previous, "older", [2])
        let dedicatedPrevious = game.appendingPathComponent("Save Sync Previous Artemis")
        try seed(dedicatedPrevious, "slot", [3])
        // A traversal of the legacy bank would fail even before changing any file.
        let poison = legacy.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: poison, withDestinationURL: legacy.appendingPathComponent("absent"))
        let sync = AetherCloudSaveSync(identity: { "scoped-test" as NSString }, cloudContainer: { cloud },
                                       managedGames: managed)
        let events = SyncEvents()
        func start(_ dir: URL, bank: String = "artemis-saves", name: String = "Mixed Game") -> AetherCloudSaveSync.Event {
            check(sync.begin(.start, path: dir.path, game: name, bank: bank) { events.record($0) })
            return events.next()
        }
        func finish(_ action: AetherCloudSaveSync.Action) -> AetherCloudSaveSync.Event.Status {
            check(sync.begin(action) { events.record($0) })
            return events.next().status
        }

        let first = start(local)
        check(first.status == .ready && first.downloaded == false)
        try check(contents(dedicated, "slot") == Data([3]))
        try check(contents(local, "slot") == Data([3]))
        check(!fm.fileExists(atPath: dedicatedPrevious.path))
        try check(contents(legacy, "slot") == Data([1]))
        try check(contents(previous, "older") == Data([2]))
        try seed(local, "changed", [4, 5])
        try fm.removeItem(at: local.appendingPathComponent("slot"))
        check(finish(.flush) == .flushed)
        check(finish(.stop) == .stopped)
        try check(contents(dedicated, "changed") == Data([4, 5]))
        check(!fm.fileExists(atPath: dedicated.appendingPathComponent("slot").path))
        try check(contents(legacy, "slot") == Data([1]))

        // Another install of the same game uses a different native spelling.
        let secondGame = managed.appendingPathComponent("Another Install/Mixed Game")
        try fm.createDirectory(at: secondGame, withIntermediateDirectories: true)
        let second = secondGame.appendingPathComponent("sAvEdAtA")
        let downloaded = start(second)
        check(downloaded.status == .ready && downloaded.downloaded == true)
        try check(contents(second, "changed") == Data([4, 5]))
        check(finish(.stop) == .stopped)
        try fm.removeItem(at: poison)
        let ordinary = game.appendingPathComponent("savedata")
        try seed(ordinary, "local", [6])
        check(start(ordinary, bank: "savedata").downloaded == true)
        try check(contents(ordinary, "slot") == Data([1]))
        try seed(ordinary, "slot", [7, 8])
        check(finish(.stop) == .stopped)
        try check(contents(legacy, "slot") == Data([7, 8]))
        try check(contents(dedicated, "changed") == Data([4, 5]))

        check(start(local, bank: "../savedata").status == .error)
        check(start(local, bank: "savedata").status == .error)
        check(start(ordinary).status == .error)
        check(start(game.appendingPathComponent("other")).status == .error)
        check(start(local, name: "Other Game").status == .error)
        check(start(game.appendingPathComponent("nested/Save")).status == .error)
        check(start(root.appendingPathComponent("Mixed Game/Save")).status == .error)
        let alias = managed.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: secondGame.deletingLastPathComponent())
        check(start(alias.appendingPathComponent("Mixed Game/sAvEdAtA")).status == .error)
        try fm.removeItem(at: local)
        try fm.createSymbolicLink(at: local, withDestinationURL: game.appendingPathComponent("missing"))
        check(start(local).status == .error)
        check(!fm.fileExists(atPath: game.appendingPathComponent("missing").path))
        try check(contents(legacy, "slot") == Data([7, 8]))
        try check(contents(dedicated, "changed") == Data([4, 5]))
        print("SAVE_SYNC_ARTEMIS_BANKS_OK: first upload, same-title remote isolation, native names, cold download, flush, recovery, invalid routes")
    }

    static func verifyCommandResults() throws {
        let service = AetherCloudSaveSync()
        let events = SyncEvents()
        let allowSetup = DispatchSemaphore(value: 0)
        check(service.begin(.flush) { event in
            events.record(event)
            precondition(allowSetup.wait(timeout: .now() + 5) == .success)
        })
        check(events.next().status == .flushed)
        check(service.begin(.start, path: "relative/savedata", game: "Game") { events.record($0) })
        check(!service.begin(.enable, path: "relative/savedata", game: "Other") { events.record($0) })
        check(service.begin(.flush) { events.record($0) })
        check(service.begin(.disable) { events.record($0) })
        allowSetup.signal()
        let failed = events.next()
        check(failed.status == .error && failed.error == "Invalid game save path.")
        check(events.next().status == .flushed)
        check(events.next().status == .disabled)
        check(service.begin(.stop) { events.record($0) })
        check(events.next().status == .stopped)

        func legacyBegin(_ command: String) -> Int32 {
            command.withCString { action in
                "relative/savedata".withCString { path in
                    "Game".withCString { game in aetherCloudSaveSyncBegin(action, path, game) }
                }
            }
        }
        func legacyResult() throws -> [String: Any] {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if let text = aetherCloudSaveSyncTakeResult() {
                    defer { free(text) }
                    let result = try JSONSerialization.jsonObject(with: Data(String(cString: text).utf8))
                    guard let payload = result as? [String: Any] else {
                        preconditionFailure("Godot save sync result is not a JSON dictionary")
                    }
                    return payload
                }
                Thread.sleep(forTimeInterval: 0.005)
            }
            preconditionFailure("No Godot save sync result")
        }
        check(legacyBegin("unknown") == 0)
        check(legacyBegin("start") == 1)
        try check(legacyResult()["status"] as? String == "error")
        check(legacyBegin("disable") == 1)
        try check(legacyResult()["status"] as? String == "disabled")
        check(aetherCloudSaveSyncTakeResult() == nil)
        print("SAVE_SYNC_COMMANDS_OK: ordered callbacks and Godot poll compatibility")
    }
}
