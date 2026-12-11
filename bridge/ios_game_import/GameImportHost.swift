import Foundation
import UIKit

@objc(AetherGameImportHost)
final class GameImportHost: NSObject, @unchecked Sendable {
    @objc static let shared = GameImportHost()
    static let flutter = GameImportHost(keepsCompletionsOnDisk: true)
    private let worker = DispatchQueue(label: "org.aether.game-import", qos: .userInitiated)
    private let lock = NSLock()
    private let keepsCompletionsOnDisk: Bool
    private var events: [[String: Any]] = []
    private var eventsAvailable: (() -> Void)?
    private var draining = false
    private var drainRequested = false
    private var cleaned = false
    private var activeURLs = Set<String>()

    private init(keepsCompletionsOnDisk: Bool = false) {
        self.keepsCompletionsOnDisk = keepsCompletionsOnDisk
        super.init()
    }

    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var games: URL { documents.appendingPathComponent("Games", isDirectory: true) }
    private var localIncoming: URL {
        // Migration only: new imports never write here.
        documents.appendingPathComponent("Import Recovery", isDirectory: true)
    }

    private func emit(_ status: String, name: String = "", bytes: Int64 = 0, path: String = "", error: String = "") {
        lock.lock()
        if !keepsCompletionsOnDisk || status == "error" {
            let event: [String: Any] = ["status": status, "name": name, "bytes": bytes, "path": path, "error": error]
            if status == "progress", events.last?["status"] as? String == status {
                events[events.count - 1] = event
            } else {
                events.append(event)
            }
        }
        let notify = eventsAvailable
        lock.unlock()
        notify?()
    }

    @objc func takeEventJSON() -> String? {
        lock.lock()
        let event = events.isEmpty ? nil : events.removeFirst()
        lock.unlock()
        guard let event, let data = try? JSONSerialization.data(withJSONObject: event) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func observeFlutterEvents(_ notify: @escaping () -> Void) {
        lock.lock()
        eventsAvailable = notify
        lock.unlock()
    }

    func takeFlutterEvents() throws -> [[String: String]] {
        let pending = try GameImportStore.pendingRegistrations(in: games)
        lock.lock()
        let notices = events
        events.removeAll()
        let copying = !activeURLs.isEmpty || draining
        lock.unlock()
        let status = ["status": "progress", "active": String(copying)]
        return [status] + notices.map { $0.mapValues { String(describing: $0) } } + pending.map { location in
            var event = ["status": "complete", "path": location.path, "name": location.lastPathComponent]
            if (try? location.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                if ["xp3", "exe", "hcb", "ain", "a"].contains(location.pathExtension.lowercased()) {
                    event["directFile"] = location.lastPathComponent
                } else {
                    event["archive"] = "true"
                }
            }
            return event
        }
    }

    func acknowledgeFlutterEvent(path: String) throws {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw CocoaError(.fileWriteInvalidFileName) }
        try GameImportStore.acknowledgeRegistration(URL(fileURLWithPath: path), in: games)
    }

    @objc func acceptURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let key = url.standardizedFileURL.path
        lock.lock()
        let inserted = activeURLs.insert(key).inserted
        lock.unlock()
        guard inserted else { return true }
        // Retain the security scope before returning to the OS's open-URL
        // callback; the copy itself runs off the rendering/UI thread.
        let scoped = url.startAccessingSecurityScopedResource()
        emit("progress", name: url.lastPathComponent)
        worker.async {
            let background = GameImportBackgroundTask()
            defer {
                background.finish()
                if scoped { url.stopAccessingSecurityScopedResource() }
                self.lock.lock()
                self.activeURLs.remove(key)
                let notify = self.eventsAvailable
                self.lock.unlock()
                notify?()
            }
            do {
                guard !GameImportStore.isInside(self.games, url) else {
                    throw GameImportStore.failure("The Games directory or its parent cannot be imported into itself.")
                }
                try self.cleanInterrupted()
                let destination = try GameImportStore.importDirect(
                    url, into: self.games, cancelled: { background.isCancelled },
                    preparePayload: self.keepsCompletionsOnDisk ? GameImportStore.markPendingRegistration : nil,
                    progress: { bytes in
                        if !self.keepsCompletionsOnDisk { self.emit("progress", name: url.lastPathComponent, bytes: bytes) }
                    }
                )
                if !self.keepsCompletionsOnDisk {
                    self.emit("complete", name: destination.lastPathComponent, path: destination.path)
                }
                // Open-in delivery may leave an OS-owned copy in Inbox. Remove
                // only that copy after success, never the external source.
                let inbox = self.documents.appendingPathComponent("Inbox", isDirectory: true)
                if GameImportStore.isInside(url, inbox), url.standardizedFileURL != inbox.standardizedFileURL {
                    try? FileManager.default.removeItem(at: url)
                }
            } catch {
                self.emit("error", name: url.lastPathComponent, error: error.localizedDescription)
            }
        }
        return true
    }

    private func cleanInterrupted() throws {
        guard !cleaned else { return }
        try GameImportStore.cleanInterrupted(in: games)
        let old = documents.appendingPathComponent(".AetherIncoming", isDirectory: true)
        let fm = FileManager.default
        if fm.fileExists(atPath: old.path) {
            try fm.createDirectory(at: localIncoming, withIntermediateDirectories: true)
            for item in try fm.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
                let target = localIncoming.appendingPathComponent(item.lastPathComponent)
                let destination = fm.fileExists(atPath: target.path) ? localIncoming.appendingPathComponent("Recovered-" + UUID().uuidString) : target
                try fm.moveItem(at: item, to: destination)
            }
            if try fm.contentsOfDirectory(atPath: old.path).isEmpty { try fm.removeItem(at: old) }
        }
        cleaned = true
    }

    @objc func consumePending() {
        if keepsCompletionsOnDisk && GameImportStore.sharedGroup == nil { return }
        lock.lock()
        guard !draining else {
            if keepsCompletionsOnDisk { drainRequested = true }
            lock.unlock()
            return
        }
        draining = true
        lock.unlock()
        worker.async {
            let background = GameImportBackgroundTask()
            defer {
                background.finish()
                self.lock.lock()
                self.draining = false
                let drainAgain = self.drainRequested
                self.drainRequested = false
                let notify = self.eventsAvailable
                self.lock.unlock()
                notify?()
                if drainAgain { self.consumePending() }
            }
            do { try self.cleanInterrupted() } catch { self.emit("error", error: error.localizedDescription) }
            var roots = self.keepsCompletionsOnDisk ? [] : [self.localIncoming]
            do { roots.append(try GameImportStore.sharedRoot()) }
            catch {
                if self.keepsCompletionsOnDisk { self.emit("error", error: error.localizedDescription) }
            }
            for root in roots {
                do {
                    try GameImportStore.cleanLegacyPartials(in: root)
                    for job in try GameImportStore.pending(in: root) {
                        if background.isCancelled { break }
                        do {
                            self.emit("progress")
                            if self.keepsCompletionsOnDisk {
                                _ = try GameImportStore.promoteForRegistration(job, into: self.games,
                                                                              cancelled: { background.isCancelled })
                                self.emit("complete")
                            } else {
                                let destination = try GameImportStore.promote(
                                    job, into: self.games, cancelled: { background.isCancelled },
                                    progress: { bytes in self.emit("progress", bytes: bytes) })
                                self.emit("complete", name: destination.lastPathComponent, path: destination.path)
                            }
                        } catch {
                            self.emit("error", error: error.localizedDescription)
                        }
                    }
                } catch {
                    self.emit("error", error: error.localizedDescription)
                }
            }
            if !self.keepsCompletionsOnDisk {
                do { try GameImportStore.revealLegacyWork(in: self.games) }
                catch { self.emit("error", error: error.localizedDescription) }
            }
        }
    }
}

private final class GameImportBackgroundTask: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    init() {
        DispatchQueue.main.async {
            self.identifier = UIApplication.shared.beginBackgroundTask(withName: "Import game") {
                self.lock.lock(); self.cancelled = true; self.lock.unlock()
                self.finish()
            }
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
