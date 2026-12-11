import Foundation
#if os(iOS)
import UIKit
#endif

final class AppleSaveSyncCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw CancellationError() }
    }
}

final class AetherCloudSaveSync: @unchecked Sendable {
    enum Action: String, Sendable {
        case enable, start, stop, disable, flush

        var preparesBank: Bool { self == .enable || self == .start }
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
    private let worker = DispatchQueue(label: "org.aether.save-sync", qos: .utility)
    private let lock = NSLock()
    private var preparing = false
    private var timer: DispatchSourceTimer?
    private var local: URL?
    private var remote: URL?
    private var uploaded: AetherSaveSyncStore.Snapshot?
    private var lastError = ""
    private var account: NSObjectProtocol?
    private let identity: @Sendable () -> NSObjectProtocol?
    private let cloudContainer: @Sendable () -> URL?

    init(identity: @escaping @Sendable () -> NSObjectProtocol? = { FileManager.default.ubiquityIdentityToken },
         cloudContainer: @escaping @Sendable () -> URL? = {
             guard let identifier = AetherCloudSaveSync.containerIdentifier else { return nil }
             return FileManager.default.url(forUbiquityContainerIdentifier: identifier)
         }) {
        self.identity = identity
        self.cloudContainer = cloudContainer
    }

    // Callbacks run on the worker. Each accepted command emits its own result;
    // a running watcher can additionally emit sync errors to its start caller.
    func begin(_ action: Action, path: String = "", game: String = "",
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
                guard path.hasPrefix("/"), !game.isEmpty, !game.hasPrefix("."),
                      !game.contains("/"), !game.contains("\\"), !game.contains("\0") else {
                    throw AetherSaveSyncStore.failure("Invalid game save path.")
                }
                let fm = FileManager.default
#if os(iOS)
                let gamesDirectory: URL? = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Games", isDirectory: true)
#else
                let gamesDirectory: URL? = nil
#endif
                let bank = try AetherSaveSyncStore.Bank(path: path, game: game, gamesDirectory: gamesDirectory)
                guard let account = identity(), let container = cloudContainer() else {
                    throw AetherSaveSyncStore.failure("iCloud Drive is unavailable. Sign in to iCloud and enable iCloud Drive for Aether.")
                }
                let local = bank.local
                let remote = bank.remote(in: container)
                try cancellation?.check()
                try AetherSaveSyncStore.recoverLocal(local)
                var downloaded = false
                if try AetherSaveSyncStore.cloudBankExists(remote) {
                    // Do not nest file read coordination inside a directory
                    // write lock: iCloud providers can otherwise deadlock.
                    try self.coordinated(remote, writing: true) { cloud in
                        guard try AetherSaveSyncStore.cloudBankExists(cloud) else {
                            throw AetherSaveSyncStore.failure("The cloud save directory disappeared. Try again.")
                        }
                        try AetherSaveSyncStore.cleanWork(in: cloud, prefix: "Save Sync File-", recursive: true)
                    }
                    try self.materialize(remote)
                    try self.coordinated(remote, writing: false) { cloud in
                        guard try AetherSaveSyncStore.cloudBankExists(cloud) else {
                            throw AetherSaveSyncStore.failure("The cloud save directory disappeared. Try again.")
                        }
                        try AetherSaveSyncStore.replaceLocal(from: cloud, to: local, commit: {
                            try cancellation?.check()
                            try commitEnable?()
                        })
                        downloaded = true
                    }
                } else {
                    try self.coordinated(remote, writing: true) { cloud in
                        guard try !AetherSaveSyncStore.cloudBankExists(cloud) else {
                            throw AetherSaveSyncStore.failure("Cloud saves appeared during setup. Please retry to download them.")
                        }
                        try cancellation?.check()
                        try fm.createDirectory(at: local, withIntermediateDirectories: true)
                        _ = try AetherSaveSyncStore.upload(from: local, to: cloud, previous: nil)
                    }
                    try commitEnable?()
                }
                self.account = account
                self.local = local; self.remote = remote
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

    private func reset() {
        timer?.cancel(); timer = nil
        local = nil; remote = nil; uploaded = nil; account = nil
    }

    private func coordinated(_ url: URL, writing: Bool, work: (URL) throws -> Void) throws {
        let coordinator = NSFileCoordinator()
        let timeout = DispatchWorkItem { coordinator.cancel() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
        defer { timeout.cancel() }
        var coordinationError: NSError?, failure: Error?
        if writing {
            coordinator.coordinate(writingItemAt: url, options: .forMerging, error: &coordinationError) { target in
                do { try work(target) } catch { failure = error }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinationError) { target in
                do { try work(target) } catch { failure = error }
            }
        }
        if let error = failure ?? coordinationError { throw error }
    }

    private func materialize(_ folder: URL) throws {
        for item in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .ubiquitousItemHasUnresolvedConflictsKey]) {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .ubiquitousItemHasUnresolvedConflictsKey])
            guard values.isSymbolicLink != true, values.ubiquitousItemHasUnresolvedConflicts != true else { throw AetherSaveSyncStore.failure("The cloud save has a conflicting version or invalid link.") }
            if values.isDirectory == true { try materialize(item) }
            else { try coordinated(item, writing: false) { _ in } }
        }
    }

    private func check(reportRepeatedErrors: Bool = false) -> Event? {
        guard let local, let remote else { return nil }
        do {
            guard let currentAccount = identity(),
                  account?.isEqual(currentAccount) == true else {
                reset()
                throw AetherSaveSyncStore.failure("The iCloud account changed. Restart the game to reconnect.")
            }
            let current = try AetherSaveSyncStore.snapshot(local)
            guard current != uploaded else { return nil }
            try coordinated(remote, writing: true) { cloud in
                self.uploaded = try AetherSaveSyncStore.upload(from: local, to: cloud, previous: self.uploaded)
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
