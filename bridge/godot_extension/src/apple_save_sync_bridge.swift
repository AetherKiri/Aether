import Foundation

// Godot's existing C API retains one pollable JSON result. The shared worker
// delivers events directly to each accepted command's caller.
private final class GodotSaveSyncBridge: @unchecked Sendable {
    static let shared = GodotSaveSyncBridge()
    private let lock = NSLock()
    private var result: String?

    func begin(_ action: AetherCloudSaveSync.Action, path: String, game: String, bank: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let started = AetherCloudSaveSync.shared.begin(action, path: path, game: game, bank: bank) { [self] event in
            record(event)
        }
        if started && action.preparesBank { result = nil }
        return started
    }

    private func record(_ event: AetherCloudSaveSync.Event) {
        guard event.status != .stopped && event.status != .flushed else { return }
        var payload: [String: Any] = ["status": event.status.rawValue]
        if let downloaded = event.downloaded { payload["downloaded"] = downloaded }
        if let error = event.error { payload["error"] = error }
        let data = try? JSONSerialization.data(withJSONObject: payload)
        lock.lock()
        defer { lock.unlock() }
        result = data.flatMap { String(data: $0, encoding: .utf8) }
    }

    func takeResult() -> UnsafeMutablePointer<CChar>? {
        lock.lock()
        defer { lock.unlock() }
        let value = result
        result = nil
        return value.map { strdup($0) }
    }
}

@_cdecl("aether_cloud_save_sync_begin")
public func aetherCloudSaveSyncBegin(_ action: UnsafePointer<CChar>?, _ path: UnsafePointer<CChar>?,
                                    _ game: UnsafePointer<CChar>?) -> Int32 {
    beginGodotSaveSync(action, path, game, bank: "savedata")
}

@_cdecl("aether_cloud_save_sync_begin_routed")
public func aetherCloudSaveSyncBeginRouted(_ action: UnsafePointer<CChar>?, _ path: UnsafePointer<CChar>?,
                                          _ game: UnsafePointer<CChar>?, _ bank: UnsafePointer<CChar>?) -> Int32 {
    guard let bank else { return 0 }
    return beginGodotSaveSync(action, path, game, bank: String(cString: bank))
}

private func beginGodotSaveSync(_ action: UnsafePointer<CChar>?, _ path: UnsafePointer<CChar>?,
                                _ game: UnsafePointer<CChar>?, bank: String) -> Int32 {
    guard let action, let path, let game,
          let command = AetherCloudSaveSync.Action(rawValue: String(cString: action)) else { return 0 }
    return GodotSaveSyncBridge.shared.begin(command, path: String(cString: path), game: String(cString: game), bank: bank) ? 1 : 0
}

@_cdecl("aether_cloud_save_sync_take_result")
public func aetherCloudSaveSyncTakeResult() -> UnsafeMutablePointer<CChar>? {
    GodotSaveSyncBridge.shared.takeResult()
}
