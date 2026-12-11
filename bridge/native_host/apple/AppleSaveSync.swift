import Foundation
#if os(iOS)
import UIKit
#endif

final class AppleSaveSyncCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var coordinator: NSFileCoordinator?

    func cancel() {
        lock.lock()
        cancelled = true
        let coordinator = self.coordinator
        lock.unlock()
        coordinator?.cancel()
    }

    func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw CancellationError() }
    }

    fileprivate func beginCoordination(_ coordinator: NSFileCoordinator) throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw CancellationError() }
        self.coordinator = coordinator
    }

    fileprivate func endCoordination() {
        lock.lock()
        coordinator = nil
        lock.unlock()
    }
}

final class AetherCloudSaveSync: @unchecked Sendable {
    enum Action: String, Sendable {
        case enable, start, stop, disable, flush

        var preparesBank: Bool { self == .enable || self == .start }
    }

    private enum Bank: String {
        case legacy = "savedata"
        case artemis = "artemis-saves"
        case realLive = "savedata_rs"
        case localizedSiglus = "savedata_zh"
        case translatedSiglus = "save_chs"

        func accepts(_ directory: String) -> Bool {
            switch self {
            case .legacy: return directory == rawValue || directory == "SaveData"
            case .artemis: return directory != "savedata" && ["save", "savedata"].contains(directory.lowercased())
            default: return directory == rawValue
            }
        }

        var previousName: String {
            switch self {
            case .legacy: return "Save Sync Previous"
            case .artemis: return "Save Sync Previous Artemis"
            default: return "Save Sync Previous-\(rawValue)"
            }
        }

        var stagingPrefix: String {
            switch self {
            case .legacy, .artemis: return "Save Sync Incoming-"
            default: return "Save Sync Incoming-\(rawValue)-"
            }
        }
    }

    struct Event: Sendable {
        enum Status: String, Sendable {
            case ready, disabled, stopped, flushed, error
            case syncError = "sync_error"
        }

        let status: Status
        var downloaded: Bool? = nil
        var error: String? = nil
    }

    static let shared = AetherCloudSaveSync()
    static var containerIdentifier: String? {
        let value = Bundle.main.object(forInfoDictionaryKey: "AetherSaveCloudContainer") as? String
        guard let value, value.hasPrefix("iCloud."), value.count > 7 else { return nil }
        return value
    }
    static var managedGamesDirectory: URL? {
#if os(iOS)
        return FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Games", isDirectory: true)
#else
        return nil
#endif
    }

    private let worker = DispatchQueue(label: "org.aether.save-sync", qos: .utility)
    private let lock = NSLock()
    private var preparing = false
    private var timer: DispatchSourceTimer?
    private var active: (local: URL, remote: URL, game: String, bank: Bank)?
    private var uploaded: AetherSaveSyncStore.Snapshot?
    private var lastError = ""
    private var account: NSObjectProtocol?
    private let identity: @Sendable () -> NSObjectProtocol?
    private let managedGames: URL?
    private let cloudContainer: @Sendable () -> URL?

    init(identity: @escaping @Sendable () -> NSObjectProtocol? = { FileManager.default.ubiquityIdentityToken },
         cloudContainer: @escaping @Sendable () -> URL? = {
             guard let identifier = AetherCloudSaveSync.containerIdentifier else { return nil }
             return FileManager.default.url(forUbiquityContainerIdentifier: identifier)
         }, managedGames: URL? = AetherCloudSaveSync.managedGamesDirectory) {
        self.managedGames = managedGames
        self.identity = identity
        self.cloudContainer = cloudContainer
    }

    // Callbacks run on the worker. Each accepted command emits its own result;
    // a running watcher can additionally emit sync errors to its start caller.
    func begin(_ action: Action, path: String = "", game: String = "", bank: String = "savedata",
               cancellation: AppleSaveSyncCancellation? = nil,
               commitEnable: (@Sendable () throws -> Void)? = nil,
               receive: @escaping @Sendable (Event) -> Void) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if action.preparesBank {
            guard !preparing else { return false }
            preparing = true
        }
#if os(iOS)
        let background = AetherSaveSyncBackgroundTask()
#endif
        worker.async { [self] in
#if os(iOS)
            defer { background.finish() }
#endif
            if !action.preparesBank {
                switch action {
                case .disable:
                    self.reset()
                    receive(Event(status: .disabled))
                case .stop:
                    let failure = self.check(reportRepeatedErrors: true)
                    self.reset()
                    receive(failure ?? Event(status: .stopped))
                case .flush:
                    receive(self.check(reportRepeatedErrors: true) ?? Event(status: .flushed))
                case .enable, .start:
                    break
                }
                return
            }
            self.reset()
            let reply: Event
            do {
                guard let bank = Bank(rawValue: bank), path.hasPrefix("/"), !path.contains("\0"),
                      !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                      !game.isEmpty, !game.hasPrefix("."),
                      !game.contains("/"), !game.contains("\\"), !game.contains("\0") else {
                    throw AetherSaveSyncStore.failure("Invalid game save path.")
                }
                let fm = FileManager.default
                guard let account = identity(), let container = cloudContainer() else {
                    throw AetherSaveSyncStore.failure("iCloud Drive is unavailable. Sign in to iCloud and enable iCloud Drive for Aether.")
                }
                let local = URL(fileURLWithPath: path, isDirectory: true)
                try validateLocal(local, game: game, bank: bank)
                let remote = container.appendingPathComponent("Documents/Games", isDirectory: true)
                    .appendingPathComponent(game, isDirectory: true).appendingPathComponent(bank.rawValue, isDirectory: true)
                try cancellation?.check()
                try AetherSaveSyncStore.recoverLocal(local, previousName: bank.previousName)
                var downloaded = false
                if try AetherSaveSyncStore.cloudBankExists(remote) {
                    // Do not nest file read coordination inside a directory
                    // write lock: iCloud providers can otherwise deadlock.
                    try self.coordinated(remote, writing: true, cancellation: cancellation) { cloud in
                        guard try AetherSaveSyncStore.cloudBankExists(cloud) else {
                            throw AetherSaveSyncStore.failure("The cloud save directory disappeared. Try again.")
                        }
                        try AetherSaveSyncStore.cleanWork(in: cloud, prefix: "Save Sync File-", recursive: true)
                    }
                    try self.materialize(remote, cancellation: cancellation)
                    try self.coordinated(remote, writing: false, cancellation: cancellation) { cloud in
                        guard try AetherSaveSyncStore.cloudBankExists(cloud) else {
                            throw AetherSaveSyncStore.failure("The cloud save directory disappeared. Try again.")
                        }
                        try self.validateLocal(local, game: game, bank: bank)
                        try AetherSaveSyncStore.replaceLocal(from: cloud, to: local, previousName: bank.previousName,
                                                             stagingPrefix: bank.stagingPrefix, commit: {
                            try cancellation?.check()
                            try commitEnable?()
                        })
                        downloaded = true
                    }
                } else {
                    try self.coordinated(remote, writing: true, cancellation: cancellation) { cloud in
                        guard try !AetherSaveSyncStore.cloudBankExists(cloud) else {
                            throw AetherSaveSyncStore.failure("Cloud saves appeared during setup. Please retry to download them.")
                        }
                        try cancellation?.check()
                        try self.validateLocal(local, game: game, bank: bank)
                        try fm.createDirectory(at: local, withIntermediateDirectories: true)
                        _ = try AetherSaveSyncStore.upload(from: local, to: cloud, previous: nil,
                                                          stagingPrefix: bank.stagingPrefix)
                    }
                    try commitEnable?()
                }
                self.account = account
                self.active = (local, remote, game, bank)
                self.uploaded = action == .start ? try AetherSaveSyncStore.snapshot(local) : nil
                self.lastError = ""
                if action == .start {
                    let timer = DispatchSource.makeTimerSource(queue: self.worker)
                    timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
                    timer.setEventHandler { [weak self] in
                        if let failure = self?.check() { receive(failure) }
                    }
                    self.timer = timer; timer.resume()
                }
                reply = Event(status: .ready, downloaded: downloaded)
            } catch {
                self.reset()
                reply = Event(status: .error, error: error.localizedDescription)
            }
            self.lock.lock()
            self.preparing = false
            self.lock.unlock()
            receive(reply)
        }
        return true
    }

    private func validateLocal(_ local: URL, game: String, bank: Bank) throws {
        if bank != .legacy && bank != .artemis {
            guard bank.accepts(local.lastPathComponent),
                  local.deletingLastPathComponent().lastPathComponent == game,
                  (try? local.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
                throw AetherSaveSyncStore.failure("Invalid game save directory.")
            }
        }
        guard let managedGames else { return }
        let invalid = AetherSaveSyncStore.failure("Each game must have its own save folder inside Games before enabling save sync.")
        let parts = local.pathComponents
        let roots = [managedGames.pathComponents, managedGames.resolvingSymlinksInPath().pathComponents]
        guard let root = roots.first(where: { parts.starts(with: $0) }),
              parts.count >= root.count + 2, local.deletingLastPathComponent().lastPathComponent == game,
              bank.accepts(local.lastPathComponent) else { throw invalid }

        // System aliases above Documents are valid. Walk from the trusted Games root
        // so even a dangling link, or a link to another game inside Games, is rejected.
        let fm = FileManager.default
        var directory = managedGames
        for part in parts.dropFirst(root.count) {
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw invalid }
            directory.appendPathComponent(part, isDirectory: true)
        }
        do {
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory else { throw invalid }
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // A first upload or download may create the bank inside its existing game.
        }
    }

    private func reset() {
        timer?.cancel(); timer = nil
        active = nil; uploaded = nil; account = nil
    }

    private func coordinated(_ url: URL, writing: Bool, cancellation: AppleSaveSyncCancellation? = nil,
                             work: (URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator()
        try cancellation?.beginCoordination(coordinator)
        defer { cancellation?.endCoordination() }
        let timeout = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
        defer { timeout.cancel() }
        var coordinationError: NSError?, failure: Error?
        func access(_ target: URL) {
            do {
                try cancellation?.check()
                try work(target)
            } catch {
                failure = error
            }
        }
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError, byAccessor: access)
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError, byAccessor: access)
        }
        if let error = failure ?? coordinationError { throw error }
    }

    private func materialize(_ folder: URL, cancellation: AppleSaveSyncCancellation?) throws {
        try cancellation?.check()
        for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .ubiquitousItemHasUnresolvedConflictsKey]) {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .ubiquitousItemHasUnresolvedConflictsKey])
            guard values.isSymbolicLink != true, values.ubiquitousItemHasUnresolvedConflicts != true else { throw AetherSaveSyncStore.failure("The cloud save has a conflicting version or invalid link.") }
            if values.isDirectory == true { try materialize(item, cancellation: cancellation) }
            else { try coordinated(item, writing: false, cancellation: cancellation) { _ in } }
        }
    }

    private func check(reportRepeatedErrors: Bool = false) -> Event? {
        guard let active else { return nil }
        do {
            guard let currentAccount = identity(),
                  account?.isEqual(currentAccount) == true else {
                reset()
                throw AetherSaveSyncStore.failure("The iCloud account changed. Restart the game to reconnect.")
            }
            try validateLocal(active.local, game: active.game, bank: active.bank)
            let current = try AetherSaveSyncStore.snapshot(active.local)
            guard current != uploaded else { return nil }
            try coordinated(active.remote, writing: true) { cloud in
                try self.validateLocal(active.local, game: active.game, bank: active.bank)
                self.uploaded = try AetherSaveSyncStore.upload(from: active.local, to: cloud, previous: self.uploaded,
                                                               stagingPrefix: active.bank.stagingPrefix)
            }
            lastError = ""
            return nil
        } catch {
            // Keep the previous fingerprint so the next second retries.
            let message = error.localizedDescription
            guard reportRepeatedErrors || message != lastError else { return nil }
            lastError = message
            return Event(status: .syncError, error: message)
        }
    }
}

#if os(iOS)
/// Give the final/background flush time to finish without blocking the UI.
private final class AetherSaveSyncBackgroundTask: @unchecked Sendable {
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    init() {
        DispatchQueue.main.async {
            self.identifier = UIApplication.shared.beginBackgroundTask(withName: "Save sync") { self.finish() }
        }
    }
    func finish() {
        DispatchQueue.main.async {
            if self.identifier != .invalid {
                UIApplication.shared.endBackgroundTask(self.identifier)
                self.identifier = .invalid
            }
        }
    }
}
#endif
